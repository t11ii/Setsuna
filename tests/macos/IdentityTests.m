#import "identity.h"
#include <stdio.h>
#include <stdlib.h>

static void require(BOOL ok, NSString *message) {
    if (!ok) {
        fprintf(stderr, "%s\n", message.UTF8String);
        exit(1);
    }
}

int main(int argc, const char **argv) {
    @autoreleasepool {
        require(argc == 3, @"Expected a fixture directory and a certificate fingerprint.");
        NSURL *dir = [NSURL fileURLWithPath:[NSString stringWithUTF8String:argv[1]] isDirectory:YES];
        NSURL *pfx = [dir URLByAppendingPathComponent:@"valid/signer.p12"];
        NSString *fingerprint = [NSString stringWithUTF8String:argv[2]];
        NSError *error = nil;
        SumiIdentity *signer = [SumiIdentity identityWithPFX:pfx password:@"sumi-test" error:&error];
        require(signer != nil, [NSString stringWithFormat:@"Could not open synthetic signing identity: %@", error]);
        require([signer.name isEqualToString:@"署名 試験"], @"Expected the certificate's Japanese common name.");
        require([signer.fingerprint caseInsensitiveCompare:fingerprint] == NSOrderedSame &&
                signer.fingerprint.length == 40, @"Expected the SHA-1 fingerprint of the leaf certificate.");
        require([SumiIdentity identityWithPFX:[dir URLByAppendingPathComponent:@"unrestricted.p12"]
                                     password:@"sumi-test" error:&error] != nil,
                @"A certificate without KU or EKU restrictions should be eligible.");

        NSData *first = [@"first PDF byte range\r\n" dataUsingEncoding:NSUTF8StringEncoding];
        const uint8_t second[] = {0x00, 0x0a, 0x7f, 0xff};
        uint8_t *der = NULL;
        size_t length = 0;
        char *message = NULL;
        int ok = sumi_identity_sign((__bridge void *)signer, first.bytes, first.length,
                                    second, sizeof(second), &der, &length, &message);
        require(ok == 1 && der && length && !message, message ? @(message) : @"Expected detached CMS.");
        NSData *signature = [NSData dataWithBytesNoCopy:der length:length freeWhenDone:YES];
        NSMutableData *content = [first mutableCopy];
        [content appendBytes:second length:sizeof(second)];
        require([signature writeToURL:[dir URLByAppendingPathComponent:@"signature.der"] options:0 error:&error] &&
                [content writeToURL:[dir URLByAppendingPathComponent:@"content.bin"] options:0 error:&error],
                @"Could not write CMS test output.");
        require(![SumiIdentity identityWithPFX:pfx password:@"incorrect" error:&error] && error,
                @"A wrong PFX password must produce an error.");
        for (NSString *file in @[@"badUsage/signer.p12", @"badPurpose/signer.p12", @"publicOnly.p12",
                                  @"invalid.p12", @"empty.p12", @"missing.p12"]) {
            error = nil;
            require(![SumiIdentity identityWithPFX:[dir URLByAppendingPathComponent:file]
                                          password:@"sumi-test" error:&error] && error,
                    [NSString stringWithFormat:@"Expected an error for %@", file]);
        }
        SumiIdentity *ec = [SumiIdentity identityWithPFX:[dir URLByAppendingPathComponent:@"ec.p12"]
                                                password:@"sumi-test" error:&error];
        require(ec != nil, [NSString stringWithFormat:@"Could not open ECDSA identity: %@", error]);
        der = NULL;
        length = 0;
        message = NULL;
        ok = sumi_identity_sign((__bridge void *)ec, first.bytes, first.length, second, sizeof(second),
                                &der, &length, &message);
        require(ok == 1 && der && length && !message, message ? @(message) : @"Expected ECDSA CMS.");
        signature = [NSData dataWithBytesNoCopy:der length:length freeWhenDone:YES];
        require([signature writeToURL:[dir URLByAppendingPathComponent:@"ec.der"] options:0 error:&error],
                @"Could not write ECDSA CMS.");
        NSURL *multi = [dir URLByAppendingPathComponent:@"multi.p12"];
        if ([NSFileManager.defaultManager fileExistsAtPath:multi.path]) {
            NSArray<SumiIdentity *> *choices = [SumiIdentity identitiesWithPFX:multi password:@"sumi-test" error:&error];
            NSSet *prints = [NSSet setWithArray:[choices valueForKey:@"fingerprint"] ?: @[]];
            require(choices.count == 2 && [prints isEqual:[NSSet setWithObjects:signer.fingerprint, ec.fingerprint, nil]],
                    @"Expected both independent PFX identities even when they share the same name.");
            require(![SumiIdentity identityWithPFX:multi password:@"sumi-test" error:&error] && error,
                    @"A singular identity lookup must reject an ambiguous PFX.");
        }
        // Failed callbacks also cross an allocator boundary. The caller owns only the error.
        uint8_t sentinel = 0;
        der = &sentinel;
        length = 9;
        ok = sumi_identity_sign(NULL, NULL, 0, NULL, 0, &der, &length, &message);
        require(ok == 0 && !der && length == 0 && message && message[0], @"Invalid signing context result.");
        free(message);
    }
    return 0;
}
