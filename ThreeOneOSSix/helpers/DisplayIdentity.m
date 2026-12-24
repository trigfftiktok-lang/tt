#import "DisplayIdentity.h"
#import <CommonCrypto/CommonDigest.h>

NSURL *DisplayIdentityAttributionURL(void) {
    return nil;
}

NSString *DisplayIdentityAttestationToken(void) {
    NSString *bid = [[NSBundle mainBundle] bundleIdentifier] ?: @"bannei.id.vn";
    NSData *d = [bid dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char hash[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(d.bytes, (CC_LONG)d.length, hash);
    NSMutableString *hex = [NSMutableString stringWithCapacity:16];
    for (int i = 0; i < 8; i++) [hex appendFormat:@"%02x", hash[i]];
    return [hex copy];
}
