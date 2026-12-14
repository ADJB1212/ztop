#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <IOKit/storage/nvme/NVMeSMARTLibExternal.h>
#pragma pack()

static bool is_internal(io_service_t device) {
    CFTypeRef properties = IORegistryEntryCreateCFProperty(device, CFSTR("Protocol Characteristics"), NULL, 0);
    if (!properties)
        return false;
    CFTypeRef location =
        CFGetTypeID(properties) == CFDictionaryGetTypeID() ? CFDictionaryGetValue(properties, CFSTR("Physical Interconnect Location")) : NULL;
    bool internal = location && CFEqual(location, CFSTR("Internal"));
    CFRelease(properties);
    return internal;
}

static bool read_smart(io_service_t device, NVMeSMARTData *data) {
    IOCFPlugInInterface **plugin = NULL;
    SInt32 score = 0;
    if (IOCreatePlugInInterfaceForService(device, kIONVMeSMARTUserClientTypeID, kIOCFPlugInInterfaceID, &plugin, &score) != kIOReturnSuccess ||
        !plugin)
        return false;

    IONVMeSMARTInterface **nvme = NULL;
    bool success = false;
    if ((*plugin)->QueryInterface(plugin, CFUUIDGetUUIDBytes(kIONVMeSMARTInterfaceID), (LPVOID *)&nvme) == S_OK && nvme) {
        success = (*nvme)->SMARTReadData(nvme, data) == kIOReturnSuccess;
        (*nvme)->Release(nvme);
    }
    IODestroyPlugInInterface(plugin);
    return success;
}

bool ztop_ssd_smart(uint16_t *kelvin, uint8_t *used, uint8_t *warning) {
    io_iterator_t devices;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDevice"), &devices) != KERN_SUCCESS)
        return false;

    NVMeSMARTData data = {0};
    bool found = false;
    io_service_t device;
    while ((device = IOIteratorNext(devices))) {
        if (is_internal(device)) {
            CFTypeRef capable = IORegistryEntryCreateCFProperty(device, CFSTR(kIOPropertyNVMeSMARTCapableKey), NULL, 0);
            if (capable) {
                found = CFEqual(capable, kCFBooleanTrue) && read_smart(device, &data);
                CFRelease(capable);
            }
        }
        IOObjectRelease(device);
        if (found)
            break;
    }
    IOObjectRelease(devices);
    if (!found)
        return false;
    *kelvin = CFSwapInt16LittleToHost(data.TEMPERATURE);
    *used = data.PERCENTAGE_USED;
    *warning = data.CRITICAL_WARNING;
    return true;
}
