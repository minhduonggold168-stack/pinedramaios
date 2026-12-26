#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef void (^PineLlamaTokenCallback)(NSString *token);

@interface PineLlamaBridge : NSObject

@property (nonatomic, readonly) BOOL isModelLoaded;
@property (nonatomic, readonly) BOOL isKVCacheActive;
@property (nonatomic, readonly, copy, nullable) NSString *loadedModelPath;
@property (nonatomic, readonly) NSInteger activeContextSize;
@property (nonatomic, readonly) BOOL backendCompiledWithLlamaCpp;

+ (instancetype)shared;

- (BOOL)loadModelAtPath:(NSString *)path
            contextSize:(NSInteger)contextSize
                threads:(NSInteger)threads
              gpuLayers:(NSInteger)gpuLayers
                  error:(NSError * _Nullable * _Nullable)error;

- (void)generatePrompt:(NSString *)prompt
          systemPrompt:(NSString *)systemPrompt
             maxTokens:(NSInteger)maxTokens
           temperature:(float)temperature
               onToken:(PineLlamaTokenCallback)onToken
            completion:(void (^)(NSString *fullText, BOOL cancelled, NSError * _Nullable error))completion;

- (void)cancelGeneration;
- (void)flushKVCache;
- (void)unloadModel;

@end

NS_ASSUME_NONNULL_END
