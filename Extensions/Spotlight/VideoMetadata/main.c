//
//  main.c
//  QLAllVideoMetadata — legacy Spotlight metadata importer (CFPlugIn)
//
//  WHY THIS FILE EXISTS
//  --------------------
//  Finder's "Show item info" line (the grey caption under an icon that reads
//  e.g. "00:03:24" for a movie) is NOT a Quick Look feature. It is rendered
//  from Spotlight's file-metadata store, specifically `kMDItemDurationSeconds`.
//  That store is filled by `mdworker`, which loads *legacy CFPlugIn*
//  `.mdimporter` bundles — the modern `CSImportExtension` app extension writes
//  into the CoreSpotlight *search* index instead and never reaches `mdls`.
//  See docs/99-KNOWN-ISSUES.md.
//
//  Apple ships 18 of these in /System/Library/Spotlight; `CoreMedia.mdimporter`
//  handles .mp4/.mov/.m4v but deliberately does not claim the `public.movie`
//  umbrella, so our own `dev.local.qlall.video.*` types are uncontested.
//
//  This file is the mandatory COM/CFPlugIn plumbing. The interface layout,
//  the two well-known UUIDs and the reference-counting contract are all fixed
//  by CoreServices — this is boilerplate, not design. The single interesting
//  line is the vtable initialiser at the bottom, which points the
//  `ImporterImportData` slot at `GetMetadataForFile`, implemented in Swift.
//
//  `PLUGIN_ID` must match the factory UUID in Info.plist's `CFPlugInFactories`
//  and `CFPlugInTypes` maps exactly, or `mdworker` silently skips the bundle.
//

#include <CoreFoundation/CoreFoundation.h>
#include <CoreFoundation/CFPlugInCOM.h>
#include <CoreServices/CoreServices.h>

#define PLUGIN_ID "531EB10C-C991-4B32-BA4B-23E530164484"

// Implemented in GetMetadataForFile.swift via @_cdecl.
Boolean GetMetadataForFile(void *thisInterface,
                           CFMutableDictionaryRef attributes,
                           CFStringRef contentTypeUTI,
                           CFStringRef pathToFile);

// Forward declarations, needed because the vtable below references them.
static void *importerQueryInterfaceThunk(void *instance, REFIID iid, LPVOID *ppv);
static ULONG importerAddRef(void *instance);
static ULONG importerRelease(void *instance);

#pragma mark - Instance

typedef struct {
    MDImporterInterfaceStruct *conduitInterface;
    CFUUIDRef factoryID;
    UInt32 refCount;
} QLAllImporterInstance;

// The one and only vtable. `mdworker` reads function pointers out of this, so
// the field order is dictated by MDImporterInterfaceStruct (IUNKNOWN_C_GUTS
// followed by the import callback).
static MDImporterInterfaceStruct kImporterInterface = {
    NULL,
    (void *)importerQueryInterfaceThunk,
    (void *)importerAddRef,
    (void *)importerRelease,
    GetMetadataForFile
};

static QLAllImporterInstance *importerAllocate(CFUUIDRef factoryID) {
    QLAllImporterInstance *instance = calloc(1, sizeof(QLAllImporterInstance));
    if (instance == NULL) { return NULL; }

    instance->conduitInterface = &kImporterInterface;
    instance->factoryID = (CFUUIDRef)CFRetain(factoryID);
    // Keeps the plug-in bundle resident for as long as this instance lives.
    CFPlugInAddInstanceForFactory(factoryID);
    instance->refCount = 1;
    return instance;
}

static void importerDeallocate(QLAllImporterInstance *instance) {
    CFUUIDRef factoryID = instance->factoryID;
    free(instance);

    if (factoryID != NULL) {
        // Order matters: drop the instance count first, then our own retain,
        // otherwise CFPlugIn may unload the bundle while we still hold the UUID.
        CFPlugInRemoveInstanceForFactory(factoryID);
        CFRelease(factoryID);
    }
}

#pragma mark - IUnknown

static void *importerQueryInterfaceThunk(void *instance, REFIID iid, LPVOID *ppv) {
    QLAllImporterInstance *self = (QLAllImporterInstance *)instance;
    CFUUIDRef requested = CFUUIDCreateFromUUIDBytes(kCFAllocatorDefault, iid);
    HRESULT result = E_NOINTERFACE;

    if (CFEqual(requested, kMDImporterInterfaceID) || CFEqual(requested, IUnknownUUID)) {
        self->conduitInterface->AddRef(self);
        *ppv = self;
        result = S_OK;
    } else {
        *ppv = NULL;
    }

    CFRelease(requested);
    return (void *)(intptr_t)result;
}

static ULONG importerAddRef(void *instance) {
    QLAllImporterInstance *self = (QLAllImporterInstance *)instance;
    self->refCount += 1;
    return self->refCount;
}

static ULONG importerRelease(void *instance) {
    QLAllImporterInstance *self = (QLAllImporterInstance *)instance;
    self->refCount -= 1;
    if (self->refCount == 0) {
        importerDeallocate(self);
        return 0;
    }
    return self->refCount;
}

#pragma mark - Factory

// Named in Info.plist under CFPlugInFactories. CFPlugIn resolves this symbol
// by name, so it must stay exported and must not be renamed or made static.
void *MetadataImporterPluginFactory(CFAllocatorRef allocator, CFUUIDRef typeID);

void *MetadataImporterPluginFactory(CFAllocatorRef allocator, CFUUIDRef typeID) {
    (void)allocator;

    if (typeID == NULL || !CFEqual(typeID, kMDImporterTypeID)) {
        return NULL;
    }

    CFUUIDRef factoryID = CFUUIDCreateFromString(kCFAllocatorDefault, CFSTR(PLUGIN_ID));
    if (factoryID == NULL) { return NULL; }

    QLAllImporterInstance *instance = importerAllocate(factoryID);
    CFRelease(factoryID);
    return instance;
}
