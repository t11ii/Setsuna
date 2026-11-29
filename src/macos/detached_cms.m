#import "detached_cms.h"
#import <CommonCrypto/CommonDigest.h>
#include <string.h>

// RFC 5652 SignedData. On macOS, CMSEncoder can reject in-memory PFX identities at finalization.
// SecKeyCreateSignature works with both in-memory identities and protected Keychain keys.
#define DER_BYTES(literal) [NSData dataWithBytes:(literal) length:sizeof(literal) - 1]

static NSData *element(uint8_t tag, NSArray<NSData *> *fields) {
    NSUInteger size = 0;
    for (NSData *field in fields) size += field.length;
    uint8_t header[2 + sizeof(size)];
    size_t offset = sizeof(header);
    if (size < 128) {
        header[--offset] = (uint8_t)size;
    } else {
        for (NSUInteger n = size; n > 0; n >>= 8) header[--offset] = (uint8_t)n;
        uint8_t count = (uint8_t)(sizeof(header) - offset);
        header[--offset] = 0x80 | count;
    }
    header[--offset] = tag;
    NSMutableData *encoded = [NSMutableData dataWithCapacity:size + sizeof(header) - offset];
    [encoded appendBytes:header + offset length:sizeof(header) - offset];
    for (NSData *field in fields) [encoded appendData:field];
    return encoded;
}

// Copy issuer and serial directly from the leaf's TBSCertificate. Normalizing the
// issuer string could break byte-for-byte identity lookup in PDF validators.
typedef struct { const uint8_t *bytes; size_t length; } DERSpan;

static BOOL readElement(DERSpan *input, uint8_t tag, DERSpan *body) {
    if (input->length < 2 || input->bytes[0] != tag) return NO;
    size_t offset = 2, length = input->bytes[1];
    if (length & 0x80) {
        size_t count = length & 0x7f;
        if (!count || count > sizeof(length) || count > input->length - offset) return NO;
        length = 0;
        for (size_t i = 0; i < count; ++i) length = (length << 8) | input->bytes[offset++];
    }
    if (length > input->length - offset) return NO;
    if (body) *body = (DERSpan){input->bytes + offset, length};
    input->bytes += offset + length;
    input->length -= offset + length;
    return YES;
}

static NSData *issuerAndSerial(NSData *leaf) {
    DERSpan cert = {leaf.bytes, leaf.length}, outer, tbs, serial;
    if (!readElement(&cert, 0x30, &outer) || !readElement(&outer, 0x30, &tbs)) return nil;
    if (tbs.length && tbs.bytes[0] == 0xa0 && !readElement(&tbs, 0xa0, NULL)) return nil;
    if (!readElement(&tbs, 0x02, &serial) || !readElement(&tbs, 0x30, NULL)) return nil;
    const uint8_t *issuerStart = tbs.bytes;
    if (!readElement(&tbs, 0x30, NULL)) return nil;
    NSData *issuer = [NSData dataWithBytes:issuerStart length:(NSUInteger)(tbs.bytes - issuerStart)];
    NSData *serialBytes = [NSData dataWithBytes:serial.bytes length:serial.length];
    return element(0x30, @[issuer, element(0x02, @[serialBytes])]);
}

static void digestRange(CC_SHA256_CTX *ctx, const uint8_t *data, size_t count) {
    while (count) {
        CC_LONG chunk = (CC_LONG)MIN(count, (size_t)UINT32_MAX);
        CC_SHA256_Update(ctx, data, chunk);
        data += chunk;
        count -= chunk;
    }
}

static NSData *cmsError(NSError **error, OSStatus code, NSString *message) {
    if (error) *error = [NSError errorWithDomain:NSOSStatusErrorDomain code:code
                                        userInfo:@{NSLocalizedDescriptionKey: message}];
    return nil;
}

NSData *sumiDetachedCMS(SecKeyRef key, NSArray *certificates, const uint8_t *first,
                        size_t firstLength, const uint8_t *second, size_t secondLength,
                        NSError **error) {
    NSData *dataOID = DER_BYTES("\x06\x09\x2a\x86\x48\x86\xf7\x0d\x01\x07\x01");
    NSData *signedDataOID = DER_BYTES("\x06\x09\x2a\x86\x48\x86\xf7\x0d\x01\x07\x02");
    NSData *sha256 = DER_BYTES("\x30\x0b\x06\x09\x60\x86\x48\x01\x65\x03\x04\x02\x01");
    NSData *version1 = DER_BYTES("\x02\x01\x01");
    NSData *algorithm = nil;
    SecKeyAlgorithm keyAlgorithm;
    if (SecKeyIsAlgorithmSupported(key, kSecKeyOperationTypeSign, kSecKeyAlgorithmRSASignatureMessagePKCS1v15SHA256)) {
        keyAlgorithm = kSecKeyAlgorithmRSASignatureMessagePKCS1v15SHA256;
        algorithm = DER_BYTES("\x30\x0d\x06\x09\x2a\x86\x48\x86\xf7\x0d\x01\x01\x01\x05\x00"); // rsaEncryption
    } else if (SecKeyIsAlgorithmSupported(key, kSecKeyOperationTypeSign, kSecKeyAlgorithmECDSASignatureMessageX962SHA256)) {
        keyAlgorithm = kSecKeyAlgorithmECDSASignatureMessageX962SHA256;
        algorithm = DER_BYTES("\x30\x0a\x06\x08\x2a\x86\x48\xce\x3d\x04\x03\x02"); // ecdsa-with-SHA256
    } else {
        return cmsError(error, errSecParam, @"The private key cannot create an RSA or ECDSA SHA-256 signature.");
    }

    NSMutableArray<NSData *> *certs = [NSMutableArray array];
    for (id cert in certificates) {
        NSData *data = CFBridgingRelease(SecCertificateCopyData((__bridge SecCertificateRef)cert));
        if (data && ![certs containsObject:data]) [certs addObject:data];
    }
    NSData *sid = issuerAndSerial(certs.firstObject);
    if (!sid) return cmsError(error, errSecDecode, @"Could not identify the signing certificate's issuer and serial number.");
    // Certificates is an implicitly tagged DER SET OF CertificateChoices.
    [certs sortUsingComparator:^NSComparisonResult(NSData *a, NSData *b) {
        int order = memcmp(a.bytes, b.bytes, MIN(a.length, b.length));
        if (order < 0) return NSOrderedAscending;
        if (order > 0) return NSOrderedDescending;
        if (a.length == b.length) return NSOrderedSame;
        return a.length < b.length ? NSOrderedAscending : NSOrderedDescending;
    }];

    CC_SHA256_CTX hash;
    CC_SHA256_Init(&hash);
    digestRange(&hash, first, firstLength);
    digestRange(&hash, second, secondLength);
    uint8_t digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(digest, &hash);

    NSData *typeAttr = DER_BYTES("\x06\x09\x2a\x86\x48\x86\xf7\x0d\x01\x09\x03");
    NSData *digestAttr = DER_BYTES("\x06\x09\x2a\x86\x48\x86\xf7\x0d\x01\x09\x04");
    NSData *octets = element(0x04, @[[NSData dataWithBytes:digest length:sizeof(digest)]]);
    // The shorter content-type Attribute sorts first in the DER SET OF signed attributes.
    NSArray *attributes = @[element(0x30, @[typeAttr, element(0x31, @[dataOID])]),
                            element(0x30, @[digestAttr, element(0x31, @[octets])])];
    NSData *toSign = element(0x31, attributes);
    CFErrorRef failure = NULL;
    NSData *signature = CFBridgingRelease(SecKeyCreateSignature(key, keyAlgorithm, (__bridge CFDataRef)toSign, &failure));
    NSError *signingError = CFBridgingRelease(failure);
    if (!signature) {
        if (signingError) {
            if (error) *error = signingError;
            return nil;
        }
        return cmsError(error, errSecInternalComponent, @"The private key could not sign the PDF.");
    }
    NSData *signer = element(0x30, @[version1, sid, sha256, element(0xa0, attributes), algorithm,
                                      element(0x04, @[signature])]);
    NSData *signedData = element(0x30, @[version1, element(0x31, @[sha256]), element(0x30, @[dataOID]),
                                         element(0xa0, certs), element(0x31, @[signer])]);
    return element(0x30, @[signedDataOID, element(0xa0, @[signedData])]);
}
