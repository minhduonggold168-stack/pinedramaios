#import "LlamaBridge.h"
#import <CoreFoundation/CoreFoundation.h>
#import <os/lock.h>
#include <atomic>
#include <string>
#include <type_traits>
#include <vector>

#if __has_include("llama.h")
#define PINE_HAS_LLAMA_CPP 1
#include "llama.h"
#else
#define PINE_HAS_LLAMA_CPP 0
#endif

#if PINE_HAS_LLAMA_CPP
template <typename Fn>
static llama_sampler *PineCreatePenaltySampler(Fn fn, int32_t nVocab, int32_t lastN, float repeatPenalty) {
    if constexpr (std::is_invocable_v<Fn, int32_t, int32_t, float, float, float>) {
        return fn(nVocab, lastN, repeatPenalty, 0.0f, 0.0f);
    } else if constexpr (std::is_invocable_v<Fn, int32_t, float, float, float>) {
        (void)nVocab;
        return fn(lastN, repeatPenalty, 0.0f, 0.0f);
    } else {
        (void)fn;
        (void)nVocab;
        (void)lastN;
        (void)repeatPenalty;
        return nullptr;
    }
}
#endif

struct PineGeneratingGuard {
    std::atomic<bool> *flag;
    ~PineGeneratingGuard() {
        if (flag) {
            flag->store(false);
        }
    }
};

static NSArray<NSString *> *PineStopSequences(void) {
    static NSArray<NSString *> *stops = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        stops = @[@"<end_of_turn>", @"<eos>", @"</s>", @"<start_of_turn>", @"<|im_end|>", @"<|endoftext|>"];
    });
    return stops;
}

static BOOL PineTruncateAtStopSequence(NSMutableString *output) {
    NSArray<NSString *> *stops = PineStopSequences();
    NSUInteger earliest = NSNotFound;
    for (NSString *stop in stops) {
        NSRange range = [output rangeOfString:stop];
        if (range.location != NSNotFound && (earliest == NSNotFound || range.location < earliest)) {
            earliest = range.location;
        }
    }
    if (earliest != NSNotFound) {
        [output deleteCharactersInRange:NSMakeRange(earliest, output.length - earliest)];
        return YES;
    }
    return NO;
}

@interface PineLlamaBridge () {
    os_unfair_lock _stateLock;
    std::atomic<bool> _cancelRequested;
    std::atomic<bool> _backendInitialized;
    std::atomic<bool> _atomicModelLoaded;
    std::atomic<bool> _atomicKVCacheActive;
    std::atomic<bool> _atomicGenerating;
    dispatch_queue_t _inferenceQueue;
#if PINE_HAS_LLAMA_CPP
    llama_model *_model;
    llama_context *_ctx;
#endif
}
@property (nonatomic, readwrite, copy, nullable) NSString *loadedModelPath;
@property (nonatomic, readwrite, copy) NSString *activeChatTemplateName;
@property (nonatomic, readwrite) NSInteger activeContextSize;
@end

@implementation PineLlamaBridge

+ (instancetype)shared {
    static PineLlamaBridge *instance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        instance = [[PineLlamaBridge alloc] initPrivate];
    });
    return instance;
}

- (instancetype)initPrivate {
    self = [super init];
    if (self) {
        _stateLock = OS_UNFAIR_LOCK_INIT;
        _cancelRequested.store(false);
        _backendInitialized.store(false);
        _atomicModelLoaded.store(false);
        _atomicKVCacheActive.store(false);
        _atomicGenerating.store(false);
        _activeChatTemplateName = @"gemma";
        dispatch_queue_attr_t attr = dispatch_queue_attr_make_with_qos_class(
            DISPATCH_QUEUE_SERIAL,
            QOS_CLASS_USER_INITIATED,
            0
        );
        _inferenceQueue = dispatch_queue_create("com.pinepocket.llama.inference", attr);
#if PINE_HAS_LLAMA_CPP
        _model = nullptr;
        _ctx = nullptr;
#endif
    }
    return self;
}

- (BOOL)isModelLoaded {
    return _atomicModelLoaded.load();
}

- (BOOL)isKVCacheActive {
    return _atomicKVCacheActive.load();
}

- (BOOL)isGenerating {
    return _atomicGenerating.load();
}

- (BOOL)backendCompiledWithLlamaCpp {
    return PINE_HAS_LLAMA_CPP == 1;
}

- (NSError *)makeErrorWithCode:(NSInteger)code message:(NSString *)message {
    return [NSError errorWithDomain:@"com.pinepocket.llama"
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: message}];
}

- (void)emitProgress:(void (^ _Nullable)(NSString *step))onProgress step:(NSString *)step {
    if (!onProgress) {
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        onProgress(step);
    });
}

- (void)flushKVCacheOnQueue {
#if PINE_HAS_LLAMA_CPP
    os_unfair_lock_lock(&_stateLock);
    llama_context *ctx = _ctx;
    os_unfair_lock_unlock(&_stateLock);
    if (ctx) {
#if defined(PINE_LLAMA_HAS_MEMORY_CLEAR) && PINE_LLAMA_HAS_MEMORY_CLEAR
        llama_memory_t mem = llama_get_memory(ctx);
        if (mem) {
            llama_memory_clear(mem, true);
        }
#elif defined(PINE_LLAMA_HAS_KV_SELF_CLEAR) && PINE_LLAMA_HAS_KV_SELF_CLEAR
        llama_kv_self_clear(ctx);
#else
        llama_kv_cache_clear(ctx);
#endif
    }
    _atomicKVCacheActive.store(false);
#endif
}

- (void)unloadModelOnQueue {
#if PINE_HAS_LLAMA_CPP
    os_unfair_lock_lock(&_stateLock);
    llama_context *ctx = _ctx;
    llama_model *model = _model;
    _ctx = nullptr;
    _model = nullptr;
    self.loadedModelPath = nil;
    self.activeChatTemplateName = @"gemma";
    self.activeContextSize = 0;
    os_unfair_lock_unlock(&_stateLock);

    if (ctx) {
        llama_free(ctx);
    }
    if (model) {
        llama_model_free(model);
    }
#endif
    _atomicModelLoaded.store(false);
    _atomicKVCacheActive.store(false);
}

- (void)loadModelAtPath:(NSString *)path
            contextSize:(NSInteger)contextSize
                threads:(NSInteger)threads
              gpuLayers:(NSInteger)gpuLayers
             onProgress:(void (^ _Nullable)(NSString *step))onProgress
             completion:(void (^)(BOOL success, NSError * _Nullable error))completion {
    NSString *pathCopy = [path copy];
    _cancelRequested.store(true);

    dispatch_async(_inferenceQueue, ^{
        if (![[NSFileManager defaultManager] fileExistsAtPath:pathCopy]) {
            NSError *err = [self makeErrorWithCode:404 message:@"Không tìm thấy tệp mô hình .gguf."];
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(NO, err);
            });
            return;
        }

#if PINE_HAS_LLAMA_CPP
        [self unloadModelOnQueue];

        [self emitProgress:onProgress step:@"1/4 Khởi tạo llama.cpp backend..."];
        if (!self->_backendInitialized.exchange(true)) {
            llama_backend_init();
        }

        [self emitProgress:onProgress step:@"2/4 Nạp mô hình .gguf (mmap)..."];
        llama_model_params mparams = llama_model_default_params();
        mparams.n_gpu_layers = (int32_t)MAX(0, gpuLayers);

        llama_model *loadedModel = llama_model_load_from_file([pathCopy UTF8String], mparams);
        if (!loadedModel) {
            NSError *err = [self makeErrorWithCode:500 message:@"llama.cpp không thể nạp tệp .gguf (kiểm tra dung lượng/SHA-256)."];
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(NO, err);
            });
            return;
        }

        NSString *detectedTemplate = @"gemma";
        const char *metaTpl = llama_model_chat_template(loadedModel, nullptr);
        if (metaTpl) {
            NSString *tplStr = [NSString stringWithUTF8String:metaTpl];
            if (tplStr && [tplStr containsString:@"<|im_start|>"]) {
                detectedTemplate = @"chatml";
            }
        }

        int32_t safeCtx = (int32_t)MAX(512, MIN(4096, contextSize));
        int32_t safeThreads = (int32_t)MAX(1, MIN(6, threads));

        NSString *step3 = [NSString stringWithFormat:@"3/4 Khởi tạo ngữ cảnh (num_ctx=%d)...", safeCtx];
        [self emitProgress:onProgress step:step3];

        llama_context_params cparams = llama_context_default_params();
        cparams.n_ctx = (uint32_t)safeCtx;
        cparams.n_batch = (uint32_t)MIN(256, safeCtx);
        cparams.n_threads = safeThreads;
        cparams.n_threads_batch = safeThreads;

        llama_context *ctx = llama_init_from_model(loadedModel, cparams);
        if (!ctx) {
            llama_model_free(loadedModel);
            NSError *err = [self makeErrorWithCode:501 message:@"Không thể khởi tạo ngữ cảnh llama.cpp (áp lực RAM hoặc Metal)."];
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(NO, err);
            });
            return;
        }

        os_unfair_lock_lock(&self->_stateLock);
        self->_model = loadedModel;
        self->_ctx = ctx;
        self.loadedModelPath = pathCopy;
        self.activeChatTemplateName = detectedTemplate;
        self.activeContextSize = safeCtx;
        os_unfair_lock_unlock(&self->_stateLock);

        self->_atomicModelLoaded.store(true);
        self->_atomicKVCacheActive.store(false);
        self->_cancelRequested.store(false);

        [self emitProgress:onProgress step:@"4/4 Sẵn sàng suy luận."];
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(YES, nil);
        });
#else
        NSError *err = [self makeErrorWithCode:503 message:@"Bản build chưa liên kết thư viện tĩnh llama.cpp (libllama_ios.a)."];
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(NO, err);
        });
#endif
    });
}

- (void)generatePrompt:(NSString *)prompt
          systemPrompt:(NSString *)systemPrompt
             maxTokens:(NSInteger)maxTokens
           temperature:(float)temperature
         repeatPenalty:(float)repeatPenalty
    stopOnBalancedJSON:(BOOL)stopOnBalancedJSON
               onToken:(PineLlamaTokenCallback)onToken
            completion:(void (^)(NSString *fullText, BOOL cancelled, NSError * _Nullable error))completion {
    NSString *promptCopy = [prompt copy];
    NSString *sysCopy = [systemPrompt copy];
    _cancelRequested.store(false);

    dispatch_async(_inferenceQueue, ^{
        self->_atomicGenerating.store(true);
        PineGeneratingGuard generatingGuard{ &self->_atomicGenerating };
#if PINE_HAS_LLAMA_CPP
        os_unfair_lock_lock(&self->_stateLock);
        llama_model *model = self->_model;
        llama_context *ctx = self->_ctx;
        NSInteger activeCtx = self.activeContextSize;
        NSString *tplName = self.activeChatTemplateName ?: @"gemma";
        os_unfair_lock_unlock(&self->_stateLock);

        if (!model || !ctx || activeCtx <= 0) {
            NSError *err = [self makeErrorWithCode:400 message:@"Mô hình AI chưa được nạp."];
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(@"", NO, err);
            });
            return;
        }

        [self flushKVCacheOnQueue];

        const llama_vocab *vocab = llama_model_get_vocab(model);
        if (!vocab) {
            NSError *err = [self makeErrorWithCode:502 message:@"Không lấy được bảng từ vựng GGUF."];
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(@"", NO, err);
            });
            return;
        }

        NSString *trimmedSys = [sysCopy stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        NSString *formatted;
        if ([tplName isEqualToString:@"chatml"]) {
            if (trimmedSys.length > 0) {
                formatted = [NSString stringWithFormat:
                    @"<|im_start|>system\n%@<|im_end|>\n<|im_start|>user\n%@<|im_end|>\n<|im_start|>assistant\n",
                    trimmedSys, promptCopy];
            } else {
                formatted = [NSString stringWithFormat:
                    @"<|im_start|>user\n%@<|im_end|>\n<|im_start|>assistant\n",
                    promptCopy];
            }
        } else {
            // Gemma templates do not have a separate system role; merge system instructions into user turn.
            if (trimmedSys.length > 0) {
                formatted = [NSString stringWithFormat:
                    @"<start_of_turn>user\n%@\n\n%@<end_of_turn>\n<start_of_turn>model\n",
                    trimmedSys, promptCopy];
            } else {
                formatted = [NSString stringWithFormat:
                    @"<start_of_turn>user\n%@<end_of_turn>\n<start_of_turn>model\n",
                    promptCopy];
            }
        }

        const char *utf8Raw = [formatted UTF8String];
        if (!utf8Raw) {
            NSError *err = [self makeErrorWithCode:400 message:@"Không mã hóa được prompt UTF-8."];
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(@"", NO, err);
            });
            return;
        }
        std::string utf8Prompt(utf8Raw);

        int32_t maxPromptTokens = (int32_t)MAX(128, activeCtx - 96);
        std::vector<llama_token> tokens(maxPromptTokens);
        int32_t nTokens = llama_tokenize(
            vocab,
            utf8Prompt.c_str(),
            (int32_t)utf8Prompt.size(),
            tokens.data(),
            (int32_t)tokens.size(),
            true,
            true
        );
        if (nTokens < 0) {
            NSError *err = [self makeErrorWithCode:413 message:@"Prompt vượt quá ngân sách num_ctx."];
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(@"", NO, err);
            });
            return;
        }
        tokens.resize(nTokens);

        if (self->_cancelRequested.load()) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(@"", YES, nil);
            });
            return;
        }

        llama_batch batch = llama_batch_get_one(tokens.data(), (int32_t)tokens.size());
        if (llama_decode(ctx, batch) != 0) {
            NSError *err = [self makeErrorWithCode:504 message:@"llama_decode thất bại trên prompt."];
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(@"", NO, err);
            });
            return;
        }

        self->_atomicKVCacheActive.store(true);

        float safeTemp = MAX(0.05f, MIN(1.5f, temperature));
        float safeRepeat = MAX(1.0f, MIN(1.5f, repeatPenalty));
        llama_sampler_chain_params sparams = llama_sampler_chain_default_params();
        llama_sampler *genSampler = llama_sampler_chain_init(sparams);
        llama_sampler_chain_add(genSampler, llama_sampler_init_top_k(40));
        llama_sampler_chain_add(genSampler, llama_sampler_init_top_p(0.9f, 1));
        if (safeRepeat > 1.001f) {
            llama_sampler *penaltySampler = PineCreatePenaltySampler(
                &llama_sampler_init_penalties,
                llama_vocab_n_tokens(vocab),
                64,
                safeRepeat
            );
            if (penaltySampler) {
                llama_sampler_chain_add(genSampler, penaltySampler);
            }
        }
        llama_sampler_chain_add(genSampler, llama_sampler_init_temp(safeTemp));
        llama_sampler_chain_add(genSampler, llama_sampler_init_dist(LLAMA_DEFAULT_SEED));

        NSMutableString *output = [NSMutableString string];
        std::string pendingUtf8;
        BOOL cancelled = NO;

        NSInteger remainingCtx = MAX(1, activeCtx - (NSInteger)nTokens - 1);
        NSInteger limit = MIN(MAX(16, MIN(768, maxTokens)), remainingCtx);

        CFAbsoluteTime lastFlushTime = CFAbsoluteTimeGetCurrent();
        NSUInteger flushedLength = 0;

        BOOL inString = NO;
        BOOL escaped = NO;
        BOOL sawOpenBrace = NO;
        NSInteger braceDepth = 0;
        NSUInteger jsonScanIndex = 0;

        for (NSInteger step = 0; step < limit; ++step) {
            if (self->_cancelRequested.load()) {
                cancelled = YES;
                break;
            }
            llama_token nextToken = llama_sampler_sample(genSampler, ctx, -1);
            if (llama_vocab_is_eog(vocab, nextToken)) {
                break;
            }

            char piece[256];
            int32_t len = llama_token_to_piece(vocab, nextToken, piece, sizeof(piece), 0, true);
            BOOL hitStop = NO;
            if (len > 0) {
                pendingUtf8.append(piece, (size_t)len);
                NSString *chunk = [[NSString alloc] initWithBytes:pendingUtf8.data()
                                                           length:pendingUtf8.size()
                                                         encoding:NSUTF8StringEncoding];
                if (chunk) {
                    pendingUtf8.clear();
                    [output appendString:chunk];
                    if (PineTruncateAtStopSequence(output)) {
                        hitStop = YES;
                    }
                } else if (pendingUtf8.size() > 8) {
                    pendingUtf8.clear();
                }
            }

            if (stopOnBalancedJSON && !hitStop && output.length > jsonScanIndex) {
                for (; jsonScanIndex < output.length; ++jsonScanIndex) {
                    unichar ch = [output characterAtIndex:jsonScanIndex];
                    if (inString) {
                        if (escaped) {
                            escaped = NO;
                        } else if (ch == '\\') {
                            escaped = YES;
                        } else if (ch == '"') {
                            inString = NO;
                        }
                    } else {
                        if (ch == '"') {
                            inString = YES;
                        } else if (ch == '{') {
                            sawOpenBrace = YES;
                            braceDepth += 1;
                        } else if (ch == '}' && sawOpenBrace) {
                            braceDepth -= 1;
                            if (braceDepth == 0) {
                                hitStop = YES;
                                jsonScanIndex += 1;
                                break;
                            }
                        }
                    }
                }
            }

            CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
            NSUInteger safeLimit = output.length > 16 ? output.length - 16 : 0;
            if (safeLimit > flushedLength && (now - lastFlushTime) >= 0.09) {
                NSString *batchChunk = [output substringWithRange:NSMakeRange(flushedLength, safeLimit - flushedLength)];
                flushedLength = safeLimit;
                lastFlushTime = now;
                dispatch_async(dispatch_get_main_queue(), ^{
                    onToken(batchChunk);
                });
            }

            if (hitStop) {
                break;
            }

            llama_batch nextBatch = llama_batch_get_one(&nextToken, 1);
            if (llama_decode(ctx, nextBatch) != 0) {
                break;
            }
        }

        if (genSampler) {
            llama_sampler_free(genSampler);
        }

        PineTruncateAtStopSequence(output);
        NSString *finalText = [output stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        (void)generatingGuard;

        dispatch_async(dispatch_get_main_queue(), ^{
            completion(finalText, cancelled, nil);
        });
#else
        (void)generatingGuard;
        NSError *err = [self makeErrorWithCode:503 message:@"Bản build chưa liên kết llama.cpp Metal iOS."];
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(@"", NO, err);
        });
#endif
    });
}

- (void)cancelGeneration {
    _cancelRequested.store(true);
}

- (void)flushKVCache {
    dispatch_async(_inferenceQueue, ^{
        [self flushKVCacheOnQueue];
    });
}

- (void)unloadModel {
    [self unloadModelWithCompletion:nil];
}

- (void)unloadModelWithCompletion:(void (^ _Nullable)(void))completion {
    _cancelRequested.store(true);
    dispatch_async(_inferenceQueue, ^{
        [self unloadModelOnQueue];
        if (completion) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion();
            });
        }
    });
}

@end
