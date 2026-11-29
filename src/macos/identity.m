#import "identity.h"
#import "detached_cms.h"
#import <CommonCrypto/CommonDigest.h>
#import <Security/Security.h>
#include <stdlib.h>
#include <string.h>

static void signingError(NSError **out, OSStatus status, NSString *description) {
    if (!out) return;
    *out = [NSError errorWithDomain:NSOSStatusErrorDomain code:status
                           userInfo:@{NSLocalizedDescriptionKey: description}];
}

static void systemError(NSError **out, OSStatus status, NSString *operation) {
    NSString *detail = CFBridgingRelease(SecCopyErrorMessageString(status, NULL));
    signingError(out, status, detail.length ? [NSString stringWithFormat:@"%@ %@", operation, detail] : operation);
}

static BOOL hasDocumentPurpose(NSArray<NSData *> *purposes) {
    // SecCertificateCopyValues returns the DER content bytes for each OID.
    const uint8_t documentSigning[] = {0x2b, 6, 1, 5, 5, 7, 3, 36};          // RFC 9336
    const uint8_t microsoft[] = {0x2b, 6, 1, 4, 1, 0x82, 0x37, 10, 3, 12}; // 1.3.6.1.4.1.311.10.3.12
    const uint8_t adobe[] = {0x2a, 0x86, 0x48, 0x86, 0xf7, 0x2f, 1, 1, 5}; // 1.2.840.113583.1.1.5
    const uint8_t anyPurpose[] = {0x55, 0x1d, 0x25, 0};
    return [purposes containsObject:[NSData dataWithBytes:documentSigning length:sizeof(documentSigning)]] ||
           [purposes containsObject:[NSData dataWithBytes:microsoft length:sizeof(microsoft)]] ||
           [purposes containsObject:[NSData dataWithBytes:adobe length:sizeof(adobe)]] ||
           [purposes containsObject:[NSData dataWithBytes:anyPurpose length:sizeof(anyPurpose)]];
}

static BOOL permitsSigning(SecCertificateRef cert) {
    NSDate *start = CFBridgingRelease(SecCertificateCopyNotValidBeforeDate(cert));
    NSDate *end = CFBridgingRelease(SecCertificateCopyNotValidAfterDate(cert));
    NSDate *now = [NSDate date];
    if (!start || !end || [start compare:now] == NSOrderedDescending || [end compare:now] == NSOrderedAscending)
        return NO;

    id ku = (__bridge id)kSecOIDKeyUsage, eku = (__bridge id)kSecOIDExtendedKeyUsage;
    NSArray *keys = @[ku, eku];
    NSDictionary *values = CFBridgingRelease(SecCertificateCopyValues(cert, (__bridge CFArrayRef)keys, NULL));
    if (!values) return NO;
    NSNumber *bits = values[ku][(__bridge id)kSecPropertyKeyValue];
    if (values[ku]) {
        if (![bits isKindOfClass:NSNumber.class]) return NO;
        // Security.framework reports kSecKeyUsageUnspecified when the certificate has no KU extension.
        UInt32 usage = bits.unsignedIntValue;
        if (usage != kSecKeyUsageUnspecified &&
            !(usage & (kSecKeyUsageDigitalSignature | kSecKeyUsageNonRepudiation))) return NO;
    }
    NSArray *purposes = values[eku][(__bridge id)kSecPropertyKeyValue];
    return !values[eku] || ([purposes isKindOfClass:NSArray.class] && hasDocumentPurpose(purposes));
}

static NSString *certificateFingerprint(SecCertificateRef cert) {
    NSData *der = CFBridgingRelease(SecCertificateCopyData(cert));
    if (!der.length || der.length > UINT32_MAX) return nil;
    // SHA-1 is the Windows-compatible identifier used by --certificate. CMS uses SHA-256.
    uint8_t digest[CC_SHA1_DIGEST_LENGTH];
    CC_SHA1(der.bytes, (CC_LONG)der.length, digest);
    NSMutableString *hex = [NSMutableString stringWithCapacity:sizeof(digest) * 2];
    for (size_t i = 0; i < sizeof(digest); ++i) [hex appendFormat:@"%02X", digest[i]];
    return hex;
}

static NSArray<SumiIdentity *> *sortedIdentities(NSArray<SumiIdentity *> *items) {
    return [items sortedArrayUsingComparator:^NSComparisonResult(SumiIdentity *a, SumiIdentity *b) {
        NSComparisonResult result = [a.name localizedStandardCompare:b.name];
        return result == NSOrderedSame ? [a.fingerprint compare:b.fingerprint] : result;
    }];
}

@implementation SumiIdentity {
    SecIdentityRef _identity;
    id _leaf;
    NSArray *_fileChain;
}

- (instancetype)initWithIdentity:(SecIdentityRef)identity fileChain:(NSArray *)chain {
    if (!(self = [super init])) return nil;
    SecCertificateRef cert = NULL;
    if (SecIdentityCopyCertificate(identity, &cert) != errSecSuccess || !cert) return nil;
    if (permitsSigning(cert)) {
        CFStringRef commonName = NULL;
        SecCertificateCopyCommonName(cert, &commonName);
        _name = CFBridgingRelease(commonName) ?: CFBridgingRelease(SecCertificateCopySubjectSummary(cert));
        _fingerprint = certificateFingerprint(cert);
        _leaf = (__bridge id)cert;
    }
    CFRelease(cert);
    if (!_name.length || !_fingerprint) return nil;
    _identity = (SecIdentityRef)CFRetain(identity);
    _fileChain = [chain copy];
    return self;
}

- (void)dealloc {
    if (_identity) CFRelease(_identity);
}

+ (NSArray<SumiIdentity *> *)identitiesWithPFX:(NSURL *)url password:(NSString *)password error:(NSError **)error {
    if (!url.isFileURL) {
        signingError(error, errSecParam, @"Select a local PFX or P12 file.");
        return nil;
    }
    NSFileHandle *file = [NSFileHandle fileHandleForReadingFromURL:url error:error];
    if (!file) return nil;
    const NSUInteger limit = 32 * 1024 * 1024;
    NSData *data = [file readDataUpToLength:limit + 1 error:error];
    [file closeAndReturnError:nil];
    if (!data) return nil;
    if (!data.length || data.length > limit) {
        signingError(error, errSecParam, @"The PFX file must be between 1 byte and 32 MiB.");
        return nil;
    }
    NSDictionary *options = @{(__bridge id)kSecImportExportPassphrase: password,
                               (__bridge id)kSecImportToMemoryOnly: @YES};
    CFArrayRef imported = NULL;
    OSStatus status = SecPKCS12Import((__bridge CFDataRef)data, (__bridge CFDictionaryRef)options, &imported);
    NSArray *items = CFBridgingRelease(imported);
    if (status != errSecSuccess) {
        if (status == errSecAuthFailed && !password.length) {
            signingError(error, status, @"macOS could not unlock the PFX with an empty password. Enter its password or export it again using a nonempty password.");
        } else {
            systemError(error, status, @"Could not open the PFX file. Check its password and format.");
        }
        return nil;
    }
    // In-memory imports can return intermediates in a separate dictionary without an identity.
    NSMutableOrderedSet *fileCertificates = [NSMutableOrderedSet orderedSet];
    for (NSDictionary *item in items) {
        NSArray *chain = item[(__bridge id)kSecImportItemCertChain];
        if (chain) [fileCertificates addObjectsFromArray:chain];
    }
    NSArray *chain = fileCertificates.array;
    NSMutableDictionary<NSString *, SumiIdentity *> *distinct = [NSMutableDictionary dictionary];
    for (NSDictionary *item in items) {
        SecIdentityRef identity = (__bridge SecIdentityRef)item[(__bridge id)kSecImportItemIdentity];
        if (!identity) continue;
        SumiIdentity *candidate = [[self alloc] initWithIdentity:identity fileChain:chain];
        if (candidate) distinct[candidate.fingerprint] = candidate;
    }
    if (!distinct.count) {
        signingError(error, errSecItemNotFound, @"The PFX needs a currently valid document-signing certificate and its private key.");
        return nil;
    }
    return sortedIdentities(distinct.allValues);
}

+ (instancetype)identityWithPFX:(NSURL *)url password:(NSString *)password error:(NSError **)error {
    NSArray<SumiIdentity *> *choices = [self identitiesWithPFX:url password:password error:error];
    if (choices.count > 1) {
        signingError(error, errSecParam, @"This PFX contains multiple signing identities. Choose a certificate in the app or use a PFX with a single signer.");
        return nil;
    }
    return choices.firstObject;
}

+ (NSArray<SumiIdentity *> *)keychainIdentities:(NSError **)error {
    NSDictionary *query = @{(__bridge id)kSecClass: (__bridge id)kSecClassIdentity,
                            (__bridge id)kSecMatchLimit: (__bridge id)kSecMatchLimitAll,
                            (__bridge id)kSecReturnRef: @YES};
    CFTypeRef result = NULL;
    OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &result);
    NSArray *identities = CFBridgingRelease(result);
    if (status == errSecItemNotFound) return @[];
    if (status != errSecSuccess) {
        systemError(error, status, @"Could not list signing identities in Keychain.");
        return nil;
    }
    NSMutableDictionary<NSString *, SumiIdentity *> *distinct = [NSMutableDictionary dictionary];
    for (id object in identities) {
        SumiIdentity *item = [[self alloc] initWithIdentity:(__bridge SecIdentityRef)object fileChain:nil];
        if (item) distinct[item.fingerprint] = item;
    }
    return sortedIdentities(distinct.allValues);
}

- (NSArray *)certificatesForCMS {
    NSArray *chain = _fileChain;
    if (!chain) {
        // This branch is reached only after someone has chosen a Keychain identity.
        SecPolicyRef policy = SecPolicyCreateBasicX509();
        SecTrustRef trust = NULL;
        if (SecTrustCreateWithCertificates((__bridge SecCertificateRef)_leaf, policy, &trust) == errSecSuccess) {
            SecTrustSetNetworkFetchAllowed(trust, false);
            // Include available issuers even for an untrusted/self-signed identity.
            (void)SecTrustEvaluateWithError(trust, NULL);
            chain = CFBridgingRelease(SecTrustCopyCertificateChain(trust));
            CFRelease(trust);
        }
        CFRelease(policy);
    }
    // Keep issuer candidates reachable from this leaf; unrelated bags in a PFX stay private.
    NSMutableDictionary<NSData *, NSMutableArray *> *bySubject = [NSMutableDictionary dictionary];
    for (id object in chain) {
        if ([object isEqual:_leaf]) continue;
        // A root is a verifier's local trust decision. Embed the intermediates.
        SecCertificateRef cert = (__bridge SecCertificateRef)object;
        NSData *issuer = CFBridgingRelease(SecCertificateCopyNormalizedIssuerSequence(cert));
        NSData *subject = CFBridgingRelease(SecCertificateCopyNormalizedSubjectSequence(cert));
        if (!issuer || !subject || [issuer isEqual:subject]) continue;
        if (!bySubject[subject]) bySubject[subject] = [NSMutableArray array];
        [bySubject[subject] addObject:object];
    }
    NSMutableArray *certificates = [NSMutableArray arrayWithObject:_leaf];
    for (NSUInteger i = 0; i < certificates.count; ++i) {
        NSData *issuer = CFBridgingRelease(SecCertificateCopyNormalizedIssuerSequence((__bridge SecCertificateRef)certificates[i]));
        NSArray *parents = issuer ? bySubject[issuer] : nil;
        if (parents) {
            [certificates addObjectsFromArray:parents];
            [bySubject removeObjectForKey:issuer];
        }
    }
    return certificates;
}

- (NSData *)signFirst:(const uint8_t *)first length:(size_t)firstLength
               second:(const uint8_t *)second length:(size_t)secondLength error:(NSError **)error {
    if (!permitsSigning((__bridge SecCertificateRef)_leaf)) {
        signingError(error, errSecParam, @"The signing certificate is no longer valid for document signing.");
        return nil;
    }
    SecKeyRef key = NULL;
    OSStatus status = SecIdentityCopyPrivateKey(_identity, &key);
    if (status != errSecSuccess || !key) {
        systemError(error, status ?: errSecItemNotFound, @"Could not access the selected private key.");
        return nil;
    }
    NSData *cms = sumiDetachedCMS(key, self.certificatesForCMS, first, firstLength, second, secondLength, error);
    CFRelease(key);
    return cms;
}
@end

int sumi_identity_sign(void *ctx, const uint8_t *a, size_t na, const uint8_t *b, size_t nb,
                       uint8_t **der, size_t *nder, char **error) {
    @autoreleasepool {
        *der = NULL;
        *nder = 0;
        *error = NULL;
        if (!ctx || (!a && na) || (!b && nb)) {
            *error = strdup("Invalid signing identity or PDF byte range.");
            return 0;
        }
        SumiIdentity *identity = (__bridge SumiIdentity *)ctx;
        NSError *failure = nil;
        NSData *cms = [identity signFirst:a length:na second:b length:nb error:&failure];
        if (!cms) {
            *error = strdup(failure.localizedDescription.UTF8String ?: "Could not create the CMS signature.");
            return 0;
        }
        *der = malloc(cms.length);
        if (!*der) {
            *error = strdup("Insufficient memory for the CMS signature.");
            return 0;
        }
        memcpy(*der, cms.bytes, cms.length);
        *nder = cms.length;
        return 1;
    }
}
