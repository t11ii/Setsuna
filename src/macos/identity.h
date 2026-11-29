#import <Foundation/Foundation.h>
#include <stdint.h>

NS_ASSUME_NONNULL_BEGIN

@interface SumiIdentity : NSObject
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
@property(nonatomic, readonly, copy) NSString *name;
@property(nonatomic, readonly, copy) NSString *fingerprint;
+ (nullable NSArray<SumiIdentity *> *)identitiesWithPFX:(NSURL *)url password:(NSString *)password
                                                  error:(NSError **)error;
+ (nullable instancetype)identityWithPFX:(NSURL *)url password:(NSString *)password
                                   error:(NSError **)error;
+ (nullable NSArray<SumiIdentity *> *)keychainIdentities:(NSError **)error;
@end

// Called synchronously while the caller retains the SumiIdentity context.
// The caller must free the returned CMS bytes or error message with free().
int sumi_identity_sign(void *_Nullable ctx, const uint8_t *_Nullable a, size_t na,
                       const uint8_t *_Nullable b, size_t nb, uint8_t *_Nullable *_Nonnull der,
                       size_t *nder, char *_Nullable *_Nonnull error);

NS_ASSUME_NONNULL_END
