#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef void (^PineLlamaTokenCallback)(NSString *token);

@interface PineLlamaBridge : NSObject

@property (nonatomic, readonly) BOOL isModelLoaded;
@property (nonatomic, readonly) BOOL isKVCacheActive;
@property (nonatomic, readonly) BOOL isGenerating;
@property (nonatomic, readonly, copy, nullable) NSString *loadedModelPath;
@property (nonatomic, readonly, copy, nullable) NSString *loadedModelDisplayName;
@property (nonatomic, readonly, copy, nullable) NSString *lastLoadError;
@property (nonatomic, readonly) NSInteger activeContextSize;
@property (nonatomic, readonly) BOOL backendCompiledWithLlamaCpp;
@property (nonatomic, readonly, copy) NSString *runtimeVersionLabel;
@property (nonatomic, readonly) BOOL supportsExperimentalQ20;
@property (nonatomic, readonly) uint64_t currentFootprintMiB;

+ (instancetype)shared;
+ (uint64_t)availableMemoryMiB;
+ (uint64_t)currentFootprintMiBStatic;

- (void)loadModelAtPath:(NSString *)path
            contextSize:(NSInteger)contextSize
                threads:(NSInteger)threads
              gpuLayers:(NSInteger)gpuLayers
             onProgress:(void (^ _Nullable)(NSString *step))onProgress
             completion:(void (^)(BOOL success, NSError * _Nullable error))completion;

- (void)generatePrompt:(NSString *)prompt
          systemPrompt:(NSString *)systemPrompt
             maxTokens:(NSInteger)maxTokens
           temperature:(float)temperature
    stopOnBalancedJSON:(BOOL)stopOnBalancedJSON
               onToken:(PineLlamaTokenCallback)onToken
            completion:(void (^)(NSString *fullText, BOOL cancelled, NSError * _Nullable error))completion;

- (void)cancelGeneration;
- (void)flushKVCache;
- (void)unloadModel;
- (void)unloadModelWithCompletion:(void (^ _Nullable)(void))completion;

@end

NS_ASSUME_NONNULL_END
