#import <Foundation/Foundation.h>
#import <Security/Security.h>

// The leaf is first in certificates. Private key operations stay in Security.framework.
NSData *sumiDetachedCMS(SecKeyRef key, NSArray *certificates, const uint8_t *first,
                        size_t firstLength, const uint8_t *second, size_t secondLength,
                        NSError **error);
