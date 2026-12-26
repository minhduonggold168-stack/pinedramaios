#import "LlamaBridge.h"
#import <os/lock.h>
#include <atomic>
#include <string>
#include <vector>

#if __has_include("llama.h")
#define PINE_HAS_LLAMA_CPP 1
#include "llama.h"
#else
#define PINE_HAS_LLAMA_CPP 0
#endif

@interface PineLlamaBridge () {
    os_unfair_lock _stateLock;
    std::atomic<bool> _cancelRequested;
    dispatch_queue_t _inferenceQueue;
#if PINE_HAS_LLAMA_CPP
    llama_model *_model;
    llama_context *_ctx;
    llama_sampler *_sampler;
#endif
}
@property (nonatomic, readwrite) BOOL isModelLoaded;
@property (nonatomic, readwrite) BOOL isKVCacheActive;
@property (nonatomic, readwrite, copy, nullable) NSString *loadedModelPath;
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
        _inferenceQueue = dispatch_queue_create("com.pinepocket.llama.inference", DISPATCH_QUEUE_SERIAL);
#if PINE_HAS_LLAMA_CPP
        _model = nullptr;
        _ctx = nullptr;
        _sampler = nullptr;
        llama_backend_init();
#endif
    }
    return self;
}

- (BOOL)backendCompiledWithLlamaCpp {
    return PINE_HAS_LLAMA_CPP == 1;
}

- (NSError *)makeErrorWithCode:(NSInteger)code message:(NSString *)message {
    return [NSError errorWithDomain:@"com.pinepocket.llama"
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: message}];
}

- (BOOL)loadModelAtPath:(NSString *)path
            contextSize:(NSInteger)contextSize
                threads:(NSInteger)threads
              gpuLayers:(NSInteger)gpuLayers
                  error:(NSError * _Nullable * _Nullable)error {
    if (![[NSFileManager defaultManager] fileExistsAtPath:path]) {
        if (error) {
            *error = [self makeErrorWithCode:404 message:@"Không tìm thấy tệp mô hình .gguf."];
        }
        return NO;
    }

#if PINE_HAS_LLAMA_CPP
    [self unloadModel];

    llama_model_params mparams = llama_model_default_params();
    mparams.n_gpu_layers = (int32_t)MAX(0, gpuLayers);
    mparams.use_mmap = true;
    mparams.use_mlock = false;

    llama_model *loadedModel = llama_model_load_from_file([path UTF8String], mparams);
    if (!loadedModel) {
        if (error) {
            *error = [self makeErrorWithCode:500 message:@"llama.cpp không thể nạp tệp .gguf (kiểm tra dung lượng/SHA-256)."];
        }
        return NO;
    }

    int32_t safeCtx = (int32_t)MAX(512, MIN(4096, contextSize));
    int32_t safeThreads = (int32_t)MAX(1, MIN(6, threads));

    llama_context_params cparams = llama_context_default_params();
    cparams.n_ctx = (uint32_t)safeCtx;
    cparams.n_batch = 256;
    cparams.n_threads = safeThreads;
    cparams.n_threads_batch = safeThreads;

    llama_context *ctx = llama_init_from_model(loadedModel, cparams);
    if (!ctx) {
        llama_model_free(loadedModel);
        if (error) {
            *error = [self makeErrorWithCode:501 message:@"Không thể khởi tạo ngữ cảnh Metal llama.cpp (áp lực RAM)."];
        }
        return NO;
    }

    llama_sampler_chain_params sparams = llama_sampler_chain_default_params();
    llama_sampler *sampler = llama_sampler_chain_init(sparams);
    llama_sampler_chain_add(sampler, llama_sampler_init_top_p(0.9f, 1));
    llama_sampler_chain_add(sampler, llama_sampler_init_temp(0.2f));
    llama_sampler_chain_add(sampler, llama_sampler_init_dist(LLAMA_DEFAULT_SEED));

    os_unfair_lock_lock(&_stateLock);
    _model = loadedModel;
    _ctx = ctx;
    _sampler = sampler;
    self.isModelLoaded = YES;
    self.isKVCacheActive = NO;
    self.loadedModelPath = path;
    self.activeContextSize = safeCtx;
    os_unfair_lock_unlock(&_stateLock);
    return YES;
#else
    if (error) {
        *error = [self makeErrorWithCode:503 message:@"Bản build chưa liên kết thư viện tĩnh llama.cpp (libllama_ios.a)."];
    }
    return NO;
#endif
}

- (void)generatePrompt:(NSString *)prompt
          systemPrompt:(NSString *)systemPrompt
             maxTokens:(NSInteger)maxTokens
           temperature:(float)temperature
               onToken:(PineLlamaTokenCallback)onToken
            completion:(void (^)(NSString *fullText, BOOL cancelled, NSError * _Nullable error))completion {
    _cancelRequested.store(false);

    dispatch_async(_inferenceQueue, ^{
#if PINE_HAS_LLAMA_CPP
        os_unfair_lock_lock(&self->_stateLock);
        llama_model *model = self->_model;
        llama_context *ctx = self->_ctx;
        llama_sampler *sampler = self->_sampler;
        os_unfair_lock_unlock(&self->_stateLock);

        if (!model || !ctx || !sampler) {
            NSError *err = [self makeErrorWithCode:400 message:@"Mô hình Gemma 3 1B chưa được nạp."];
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(@"", NO, err);
            });
            return;
        }

        [self flushKVCache];
        const llama_vocab *vocab = llama_model_get_vocab(model);
        if (!vocab) {
            NSError *err = [self makeErrorWithCode:502 message:@"Không lấy được bảng từ vựng GGUF."];
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(@"", NO, err);
            });
            return;
        }

        NSString *formatted = [NSString stringWithFormat:
            @"<start_of_turn>user\n%@\n\n%@<end_of_turn>\n<start_of_turn>model\n",
            systemPrompt, prompt];
        std::string utf8Prompt([formatted UTF8String]);

        int32_t maxPromptTokens = (int32_t)MAX(128, self.activeContextSize - 64);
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

        llama_batch batch = llama_batch_get_one(tokens.data(), (int32_t)tokens.size());
        if (llama_decode(ctx, batch) != 0) {
            NSError *err = [self makeErrorWithCode:504 message:@"llama_decode thất bại trên prompt."];
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(@"", NO, err);
            });
            return;
        }

        os_unfair_lock_lock(&self->_stateLock);
        self.isKVCacheActive = YES;
        os_unfair_lock_unlock(&self->_stateLock);

        (void)temperature;
        NSMutableString *output = [NSMutableString string];
        BOOL cancelled = NO;
        NSInteger limit = MAX(16, MIN(768, maxTokens));

        for (NSInteger step = 0; step < limit; ++step) {
            if (self->_cancelRequested.load()) {
                cancelled = YES;
                break;
            }
            llama_token nextToken = llama_sampler_sample(sampler, ctx, -1);
            if (llama_vocab_is_eog(vocab, nextToken)) {
                break;
            }

            char piece[256];
            int32_t len = llama_token_to_piece(vocab, nextToken, piece, sizeof(piece), 0, true);
            if (len > 0) {
                NSString *chunk = [[NSString alloc] initWithBytes:piece length:(NSUInteger)len encoding:NSUTF8StringEncoding];
                if (chunk) {
                    if ([chunk containsString:@"<end_of_turn>"]) {
                        NSString *trimmed = [chunk componentsSeparatedByString:@"<end_of_turn>"].firstObject;
                        if (trimmed.length > 0) {
                            [output appendString:trimmed];
                            dispatch_async(dispatch_get_main_queue(), ^{ onToken(trimmed); });
                        }
                        break;
                    }
                    [output appendString:chunk];
                    dispatch_async(dispatch_get_main_queue(), ^{ onToken(chunk); });
                }
            }

            llama_batch nextBatch = llama_batch_get_one(&nextToken, 1);
            if (llama_decode(ctx, nextBatch) != 0) {
                break;
            }
        }

        NSString *finalText = [output stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(finalText, cancelled, nil);
        });
#else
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
#if PINE_HAS_LLAMA_CPP
    os_unfair_lock_lock(&_stateLock);
    if (_ctx) {
#if defined(PINE_LLAMA_HAS_MEMORY_CLEAR) && PINE_LLAMA_HAS_MEMORY_CLEAR
        llama_memory_t mem = llama_get_memory(_ctx);
        if (mem) {
            llama_memory_clear(mem, true);
        }
#elif defined(PINE_LLAMA_HAS_KV_SELF_CLEAR) && PINE_LLAMA_HAS_KV_SELF_CLEAR
        llama_kv_self_clear(_ctx);
#else
        llama_kv_cache_clear(_ctx);
#endif
    }
    self.isKVCacheActive = NO;
    os_unfair_lock_unlock(&_stateLock);
#endif
}

- (void)unloadModel {
    _cancelRequested.store(true);
#if PINE_HAS_LLAMA_CPP
    os_unfair_lock_lock(&_stateLock);
    if (_sampler) {
        llama_sampler_free(_sampler);
        _sampler = nullptr;
    }
    if (_ctx) {
        llama_free(_ctx);
        _ctx = nullptr;
    }
    if (_model) {
        llama_model_free(_model);
        _model = nullptr;
    }
    self.isModelLoaded = NO;
    self.isKVCacheActive = NO;
    self.loadedModelPath = nil;
    os_unfair_lock_unlock(&_stateLock);
#endif
}

@end
