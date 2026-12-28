#import "LlamaBridge.h"
#import <CoreFoundation/CoreFoundation.h>
#import <mach/mach.h>
#import <os/lock.h>
#import <os/proc.h>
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

static uint64_t PineCurrentFootprintMiB(void) {
    task_vm_info_data_t info;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    kern_return_t kr = task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count);
    if (kr != KERN_SUCCESS) {
        return 0;
    }
    return (uint64_t)(info.phys_footprint / (1024 * 1024));
}

static uint64_t PineAvailableMemoryMiB(void) {
#if TARGET_OS_IPHONE && !TARGET_OS_SIMULATOR
    size_t avail = os_proc_available_memory();
    return (uint64_t)(avail / (1024 * 1024));
#else
    return 0;
#endif
}

static BOOL PineIsLowRAMDevice(void) {
    return [NSProcessInfo processInfo].physicalMemory <= 4500000000ULL;
}

#if PINE_HAS_LLAMA_CPP
template <typename T, typename = void>
struct PineHasUseMmap : std::false_type {};
template <typename T>
struct PineHasUseMmap<T, std::void_t<decltype(std::declval<T &>().use_mmap)>> : std::true_type {};

template <typename T>
static inline void PineTryEnableMmap(T &mparams) {
    if constexpr (PineHasUseMmap<T>::value) {
        mparams.use_mmap = true;
    }
}

template <typename T, typename = void>
struct PineHasKVTypes : std::false_type {};
template <typename T>
struct PineHasKVTypes<T, std::void_t<decltype(std::declval<T &>().type_k), decltype(std::declval<T &>().type_v)>> : std::true_type {};

template <typename T>
static inline bool PineTryEnableQ8KVCache(T &cparams) {
    if constexpr (PineHasKVTypes<T>::value) {
        cparams.type_k = GGML_TYPE_Q8_0;
        cparams.type_v = GGML_TYPE_Q8_0;
        return true;
    }
    return false;
}
#endif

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
@property (nonatomic, readwrite, copy, nullable) NSString *loadedModelDisplayName;
@property (nonatomic, readwrite, copy, nullable) NSString *lastLoadError;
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

+ (uint64_t)availableMemoryMiB {
    return PineAvailableMemoryMiB();
}

+ (uint64_t)currentFootprintMiBStatic {
    return PineCurrentFootprintMiB();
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

- (NSString *)runtimeVersionLabel {
#if defined(PINE_LLAMA_SUPPORTS_PTQ1_0) && PINE_LLAMA_SUPPORTS_PTQ1_0
    return @"llama.cpp v1.2.0 / ggml v1.3.0 (PTQ1_0 · Q2_0 · Q3_K_M)";
#elif defined(PINE_LLAMA_SUPPORTS_Q2_0) && PINE_LLAMA_SUPPORTS_Q2_0
    return @"llama.cpp v1.2.0 / ggml v1.3.0 (Q2_0 · Q3_K_M)";
#else
    return @"llama.cpp v1.2.0 / ggml v1.3.0 (Q3_K_M · Metal)";
#endif
}

- (BOOL)supportsExperimentalQ20 {
#if (defined(PINE_LLAMA_SUPPORTS_Q2_0) && PINE_LLAMA_SUPPORTS_Q2_0) || (defined(PINE_LLAMA_SUPPORTS_PTQ1_0) && PINE_LLAMA_SUPPORTS_PTQ1_0)
    return YES;
#elif PINE_HAS_LLAMA_CPP
    return YES;
#else
    return NO;
#endif
}

- (uint64_t)currentFootprintMiB {
    return PineCurrentFootprintMiB();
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
    self.loadedModelDisplayName = nil;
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
        NSString *modelName = [pathCopy lastPathComponent] ?: @"model.gguf";
        NSFileManager *fm = [NSFileManager defaultManager];
        if (![fm fileExistsAtPath:pathCopy]) {
            NSString *msg = [NSString stringWithFormat:@"[file_missing] Không tìm thấy tệp %@ tại %@", modelName, pathCopy];
            self.lastLoadError = msg;
            NSError *err = [self makeErrorWithCode:404 message:msg];
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(NO, err);
            });
            return;
        }

        unsigned long long fileSizeBytes = 0;
        NSDictionary *attrs = [fm attributesOfItemAtPath:pathCopy error:nil];
        if (attrs[NSFileSize]) {
            fileSizeBytes = [attrs[NSFileSize] unsignedLongLongValue];
        }

#if PINE_HAS_LLAMA_CPP
        [self unloadModelOnQueue];
        self.lastLoadError = nil;

        [self emitProgress:onProgress step:@"1/4 Khởi tạo llama.cpp backend..."];
        if (!self->_backendInitialized.exchange(true)) {
            llama_backend_init();
        }

        BOOL lowRAM = PineIsLowRAMDevice();
        BOOL isLargeModel = (fileSizeBytes >= 1000000000ULL);
        uint64_t footprintBefore = PineCurrentFootprintMiB();
        uint64_t availBefore = PineAvailableMemoryMiB();
        if (lowRAM && ((availBefore > 0 && availBefore < 160) || (availBefore == 0 && footprintBefore >= 1650))) {
            NSString *msg = [NSString stringWithFormat:@"[oom_guard] RAM quá thấp trước khi nạp %@ (phys_footprint=%llu MiB, còn trống=%llu MiB).", modelName, (unsigned long long)footprintBefore, (unsigned long long)availBefore];
            self.lastLoadError = msg;
            NSError *err = [self makeErrorWithCode:507 message:msg];
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(NO, err);
            });
            return;
        }

        [self emitProgress:onProgress step:[NSString stringWithFormat:@"2/4 Nạp %@ (mmap)...", modelName]];
        llama_model_params mparams = llama_model_default_params();
        mparams.n_gpu_layers = (int32_t)MAX(0, gpuLayers);
        PineTryEnableMmap(mparams);

        llama_model *loadedModel = llama_model_load_from_file([pathCopy UTF8String], mparams);
        if (!loadedModel) {
            uint64_t fpFail = PineCurrentFootprintMiB();
            uint64_t avFail = PineAvailableMemoryMiB();
            NSString *msg = [NSString stringWithFormat:@"[load_failed] llama.cpp không nạp được %@ (%.0f MB; phys_footprint=%llu MiB, còn trống=%llu MiB). Kiểm tra định dạng/SHA hoặc dung lượng RAM.", modelName, (double)fileSizeBytes / (1024.0 * 1024.0), (unsigned long long)fpFail, (unsigned long long)avFail];
            self.lastLoadError = msg;
            NSError *err = [self makeErrorWithCode:500 message:msg];
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(NO, err);
            });
            return;
        }

        uint64_t footprintAfterModel = PineCurrentFootprintMiB();
        uint64_t availAfterModel = PineAvailableMemoryMiB();
        if (lowRAM && ((availAfterModel > 0 && availAfterModel < 140) || (availAfterModel == 0 && footprintAfterModel >= 1750))) {
            llama_model_free(loadedModel);
            NSString *msg = [NSString stringWithFormat:@"[oom_guard] %@ vượt ngưỡng bộ nhớ sau nạp trọng số (phys_footprint=%llu MiB, còn trống=%llu MiB).", modelName, (unsigned long long)footprintAfterModel, (unsigned long long)availAfterModel];
            self.lastLoadError = msg;
            NSError *err = [self makeErrorWithCode:507 message:msg];
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(NO, err);
            });
            return;
        }

        int32_t safeCtx;
        int32_t safeBatch;
        if (lowRAM) {
            safeCtx = isLargeModel ? 768 : (int32_t)MAX(512, MIN(1024, contextSize));
            safeBatch = 128;
        } else {
            safeCtx = (int32_t)MAX(512, MIN(4096, contextSize));
            safeBatch = (int32_t)MIN(256, safeCtx);
        }
        int32_t safeThreads = (int32_t)MAX(1, MIN(6, threads));

        NSString *step3 = [NSString stringWithFormat:@"3/4 Khởi tạo ngữ cảnh (n_ctx=%d, n_batch=%d)...", safeCtx, safeBatch];
        [self emitProgress:onProgress step:step3];

        llama_context_params cparams = llama_context_default_params();
        cparams.n_ctx = (uint32_t)safeCtx;
        cparams.n_batch = (uint32_t)safeBatch;
        cparams.n_threads = safeThreads;
        cparams.n_threads_batch = safeThreads;
        if (lowRAM) {
            PineTryEnableQ8KVCache(cparams);
        }

        llama_context *ctx = llama_init_from_model(loadedModel, cparams);
        if (!ctx) {
            llama_model_free(loadedModel);
            uint64_t fpCtx = PineCurrentFootprintMiB();
            uint64_t avCtx = PineAvailableMemoryMiB();
            NSString *msg = [NSString stringWithFormat:@"[ctx_failed] Không tạo được context cho %@ (n_ctx=%d, n_batch=%d, gpu=%ld; phys_footprint=%llu MiB, còn trống=%llu MiB).", modelName, safeCtx, safeBatch, (long)gpuLayers, (unsigned long long)fpCtx, (unsigned long long)avCtx];
            self.lastLoadError = msg;
            NSError *err = [self makeErrorWithCode:501 message:msg];
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(NO, err);
            });
            return;
        }

        uint64_t footprintAfterCtx = PineCurrentFootprintMiB();
        uint64_t availAfterCtx = PineAvailableMemoryMiB();
        if (lowRAM && ((availAfterCtx > 0 && availAfterCtx < 120) || (availAfterCtx == 0 && footprintAfterCtx >= 1800))) {
            llama_free(ctx);
            llama_model_free(loadedModel);
            NSString *msg = [NSString stringWithFormat:@"[oom_guard] %@ chạm sát giới hạn RAM sau tạo context (phys_footprint=%llu MiB, còn trống=%llu MiB).", modelName, (unsigned long long)footprintAfterCtx, (unsigned long long)availAfterCtx];
            self.lastLoadError = msg;
            NSError *err = [self makeErrorWithCode:507 message:msg];
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(NO, err);
            });
            return;
        }

        os_unfair_lock_lock(&self->_stateLock);
        self->_model = loadedModel;
        self->_ctx = ctx;
        self.loadedModelPath = pathCopy;
        self.loadedModelDisplayName = modelName;
        self.activeContextSize = safeCtx;
        self.lastLoadError = nil;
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
    stopOnBalancedJSON:(BOOL)stopOnBalancedJSON
               onToken:(PineLlamaTokenCallback)onToken
            completion:(void (^)(NSString *fullText, BOOL cancelled, NSError * _Nullable error))completion {
    NSString *promptCopy = [prompt copy];
    NSString *sysCopy = [systemPrompt copy];
    _cancelRequested.store(false);

    dispatch_async(_inferenceQueue, ^{
        self->_atomicGenerating.store(true);
#if PINE_HAS_LLAMA_CPP
        os_unfair_lock_lock(&self->_stateLock);
        llama_model *model = self->_model;
        llama_context *ctx = self->_ctx;
        NSInteger activeCtx = self.activeContextSize;
        os_unfair_lock_unlock(&self->_stateLock);

        if (!model || !ctx || activeCtx <= 0) {
            self->_atomicGenerating.store(false);
            uint64_t fp = PineCurrentFootprintMiB();
            uint64_t av = PineAvailableMemoryMiB();
            NSString *reason = self.lastLoadError.length > 0
                ? self.lastLoadError
                : [NSString stringWithFormat:@"Mô hình cục bộ chưa sẵn sàng (có thể vừa bị giải phóng RAM: phys_footprint=%llu MiB, còn trống=%llu MiB).", (unsigned long long)fp, (unsigned long long)av];
            NSError *err = [self makeErrorWithCode:400 message:reason];
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(@"", NO, err);
            });
            return;
        }

        [self flushKVCacheOnQueue];

        const llama_vocab *vocab = llama_model_get_vocab(model);
        if (!vocab) {
            self->_atomicGenerating.store(false);
            NSError *err = [self makeErrorWithCode:502 message:@"Không lấy được bảng từ vựng GGUF."];
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(@"", NO, err);
            });
            return;
        }

        NSString *trimmedSys = [sysCopy stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        NSString *formatted;
        if (trimmedSys.length > 0) {
            formatted = [NSString stringWithFormat:
                @"<start_of_turn>user\n%@\n\n%@<end_of_turn>\n<start_of_turn>model\n",
                trimmedSys, promptCopy];
        } else {
            formatted = [NSString stringWithFormat:
                @"<start_of_turn>user\n%@<end_of_turn>\n<start_of_turn>model\n",
                promptCopy];
        }

        const char *utf8Raw = [formatted UTF8String];
        if (!utf8Raw) {
            self->_atomicGenerating.store(false);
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
            self->_atomicGenerating.store(false);
            NSError *err = [self makeErrorWithCode:413 message:@"Prompt vượt quá ngân sách num_ctx."];
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(@"", NO, err);
            });
            return;
        }
        tokens.resize(nTokens);

        if (self->_cancelRequested.load()) {
            self->_atomicGenerating.store(false);
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(@"", YES, nil);
            });
            return;
        }

        llama_batch batch = llama_batch_get_one(tokens.data(), (int32_t)tokens.size());
        if (llama_decode(ctx, batch) != 0) {
            self->_atomicGenerating.store(false);
            NSError *err = [self makeErrorWithCode:504 message:@"llama_decode thất bại trên prompt."];
            dispatch_async(dispatch_get_main_queue(), ^{
                completion(@"", NO, err);
            });
            return;
        }

        self->_atomicKVCacheActive.store(true);

        float safeTemp = MAX(0.05f, MIN(1.5f, temperature));
        llama_sampler_chain_params sparams = llama_sampler_chain_default_params();
        llama_sampler *genSampler = llama_sampler_chain_init(sparams);
        llama_sampler_chain_add(genSampler, llama_sampler_init_top_p(0.9f, 1));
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

        BOOL lowRAMGen = PineIsLowRAMDevice();
        BOOL hitMemoryCeiling = NO;
        for (NSInteger step = 0; step < limit; ++step) {
            if (self->_cancelRequested.load()) {
                cancelled = YES;
                break;
            }
            if (lowRAMGen && (step % 16 == 0)) {
                uint64_t avNow = PineAvailableMemoryMiB();
                uint64_t fpNow = PineCurrentFootprintMiB();
                if ((avNow > 0 && avNow < 130) || (avNow == 0 && fpNow >= 1800)) {
                    cancelled = YES;
                    hitMemoryCeiling = YES;
                    break;
                }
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
        if (hitMemoryCeiling) {
            [self flushKVCacheOnQueue];
        }
        NSString *finalText = [output stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        self->_atomicGenerating.store(false);

        dispatch_async(dispatch_get_main_queue(), ^{
            completion(finalText, cancelled, nil);
        });
#else
        self->_atomicGenerating.store(false);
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
