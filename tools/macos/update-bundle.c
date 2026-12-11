#include <CoreFoundation/CoreFoundation.h>
#include <Security/Security.h>
#include <stdio.h>
#include <string.h>

static OSStatus open_bundle(const char *path, SecStaticCodeRef *code) {
    CFURLRef url = CFURLCreateFromFileSystemRepresentation(
        NULL, (const UInt8 *)path, strlen(path), true);
    if (!url) {
        return errSecParam;
    }
    OSStatus status = SecStaticCodeCreateWithPath(url, kSecCSDefaultFlags, code);
    CFRelease(url);
    return status;
}

int main(int argc, char **argv) {
    if (argc != 4) {
        return 2;
    }
    if (strcmp(argv[1], "swap") == 0) {
        if (renamex_np(argv[2], argv[3], RENAME_SWAP) == 0) {
            return 0;
        }
        perror("Atomic app replacement failed");
        return 1;
    }
    if (strcmp(argv[1], "verify") != 0) {
        return 2;
    }

    SecStaticCodeRef current = NULL;
    SecStaticCodeRef next = NULL;
    SecRequirementRef requirement = NULL;
    OSStatus status = open_bundle(argv[2], &current);
    if (status == errSecSuccess) {
        status = SecCodeCopyDesignatedRequirement(current, kSecCSDefaultFlags, &requirement);
    }
    if (status == errSecSuccess) {
        status = open_bundle(argv[3], &next);
    }
    if (status == errSecSuccess) {
        status = SecStaticCodeCheckValidity(next, kSecCSCheckAllArchitectures |
            kSecCSCheckNestedCode | kSecCSStrictValidate, requirement);
    }
    if (requirement) CFRelease(requirement);
    if (next) CFRelease(next);
    if (current) CFRelease(current);
    if (status == errSecSuccess) {
        return 0;
    }
    CFStringRef message = SecCopyErrorMessageString(status, NULL);
    char detail[512] = {0};
    if (message) {
        CFStringGetCString(message, detail, sizeof(detail), kCFStringEncodingUTF8);
        CFRelease(message);
    }
    fprintf(stderr, "The update does not satisfy the installed app's signing requirement (%d). %s\n",
        (int)status, detail);
    return 1;
}
