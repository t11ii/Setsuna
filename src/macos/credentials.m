#import "credentials.h"
#include <stdio.h>
#include <unistd.h>

static NSError *CredentialError(NSString *message) {
    return [NSError errorWithDomain:@"Setsuna.Identity" code:1
                           userInfo:@{NSLocalizedDescriptionKey: message}];
}

static SumiIdentity *PickIdentity(NSArray<SumiIdentity *> *items) {
    NSAlert *alert = [NSAlert new];
    alert.messageText = @"Choose a signing identity";
    alert.informativeText = @"Select the certificate whose private key should sign this PDF.";
    NSPopUpButton *picker = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(0, 0, 420, 28) pullsDown:NO];
    for (SumiIdentity *item in items) {
        [picker addItemWithTitle:[NSString stringWithFormat:@"%@  ·  %@", item.name, item.fingerprint]];
    }
    alert.accessoryView = picker;
    [alert addButtonWithTitle:@"Use Certificate"];
    [alert addButtonWithTitle:@"Cancel"];
    return [alert runModal] == NSAlertFirstButtonReturn ? items[picker.indexOfSelectedItem] : nil;
}

SumiIdentity *SumiChooseKeychain(NSError **error) {
    NSArray<SumiIdentity *> *items = [SumiIdentity keychainIdentities:error];
    if (!items) return nil;
    if (!items.count) {
        *error = CredentialError(@"No signing identity was found in Keychain. Choose a .pfx or .p12 file to use a certificate with its private key.");
        return nil;
    }
    return PickIdentity(items);
}

SumiIdentity *SumiOpenPFX(NSURL *url, NSError **error) {
    NSAlert *alert = [NSAlert new];
    alert.messageText = @"Certificate password";
    alert.informativeText = url.lastPathComponent;
    NSSecureTextField *password = [[NSSecureTextField alloc] initWithFrame:NSMakeRect(0, 0, 320, 25)];
    password.placeholderString = @"Password";
    alert.accessoryView = password;
    [alert addButtonWithTitle:@"Unlock"];
    [alert addButtonWithTitle:@"Cancel"];
    alert.window.initialFirstResponder = password;
    if ([alert runModal] != NSAlertFirstButtonReturn) return nil;
    NSArray<SumiIdentity *> *items = [SumiIdentity identitiesWithPFX:url password:password.stringValue error:error];
    password.stringValue = @"";
    return items.count > 1 ? PickIdentity(items) : items.firstObject;
}

static void EnableDialogs(void) {
    [NSApplication sharedApplication];
    [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
    [NSApp activate];
}

char *sumi_native_identities(char **failure) {
    @autoreleasepool {
        NSError *error = nil;
        NSArray *items = [SumiIdentity keychainIdentities:&error];
        NSMutableArray *rows = [NSMutableArray array];
        for (SumiIdentity *item in items) {
            [rows addObject:@{@"name":item.name, @"thumbprint":item.fingerprint, @"store":@"Keychain"}];
        }
        NSData *data = items ? [NSJSONSerialization dataWithJSONObject:rows options:0 error:&error] : nil;
        if (!data) { *failure = strdup(error.localizedDescription.UTF8String ?: "Could not list identities."); return NULL; }
        return strdup([[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding].UTF8String);
    }
}

static NSString *PasswordFromPipe(NSError **error) {
    if (isatty(STDIN_FILENO)) {
        *error = CredentialError(@"Pipe one line to --password-stdin, or omit this flag to use the secure password dialog.");
        return nil;
    }
    char bytes[4096];
    size_t length = 0;
    int ch;
    while ((ch = fgetc(stdin)) != EOF && ch != '\n' && length < sizeof(bytes)) bytes[length++] = ch;
    NSString *password = nil;
    if (length < sizeof(bytes) && (length || ch == '\n')) {
        if (length && bytes[length - 1] == '\r') --length;
        password = [[NSString alloc] initWithBytes:bytes length:length encoding:NSUTF8StringEncoding];
    }
    memset_s(bytes, sizeof(bytes), 0, sizeof(bytes));
    if (!password) *error = CredentialError(@"Supply one UTF-8 password line of fewer than 4096 bytes.");
    return password;
}

void *sumi_native_choose(const char *path, const char *fingerprint, int fromStdin, char **name, char **failure) {
    @autoreleasepool {
        NSError *error = nil;
        SumiIdentity *identity = nil;
        if (path) {
            NSURL *url = [NSURL fileURLWithFileSystemRepresentation:path isDirectory:NO relativeToURL:nil];
            if (fromStdin) {
                NSString *password = PasswordFromPipe(&error);
                if (password) identity = [SumiIdentity identityWithPFX:url password:password error:&error];
            } else { EnableDialogs(); identity = SumiOpenPFX(url, &error); }
        } else if (fingerprint) {
            NSString *wanted = [NSString stringWithUTF8String:fingerprint];
            for (SumiIdentity *item in [SumiIdentity keychainIdentities:&error]) {
                if ([item.fingerprint caseInsensitiveCompare:wanted] == NSOrderedSame) { identity = item; break; }
            }
            if (!identity && !error) error = CredentialError(@"No eligible Keychain identity matches that thumbprint.");
        } else { EnableDialogs(); identity = SumiChooseKeychain(&error); }
        if (!identity) { *failure = strdup(error.localizedDescription.UTF8String ?: "Certificate selection was cancelled."); return NULL; }
        *name = strdup(identity.name.UTF8String);
        return (void *)CFBridgingRetain(identity);
    }
}

void sumi_native_release(void *identity) { CFRelease(identity); }
