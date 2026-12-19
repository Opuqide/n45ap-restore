#import "restore.h"
#import <IOKit/IOCFPlugIn.h>
#import <IOKit/IOKitLib.h>
#import <IOKit/usb/IOUSBLib.h>
#import <sys/socket.h>
#import <sys/un.h>
#import <unistd.h>

// A running iPod offers three USB configurations. usbmuxd needs the one holding the mux
// interface (class 255/254/2); recent macOS leaves this model on another, so neither
// usbmuxd nor the restore library ever sees the Restore OS.

#define kAppleVendorID 0x05ac
#define kIPodTouch1GProductID 0x1291 // iPhone is 0x1290 and iPhone 3G is 0x1292

static BOOL hasMuxInterface(IOUSBConfigurationDescriptorPtr config) {
    const uint8_t *bytes = (const uint8_t *)config;
    int total = USBToHostWord(config->wTotalLength);
    for (int i = 0; i + 8 < total && bytes[i]; i += bytes[i])
        if (bytes[i + 1] == kUSBInterfaceDesc && bytes[i + 5] == 255 && bytes[i + 6] == 254 && bytes[i + 7] == 2)
            return YES;
    return NO;
}

static IOUSBDeviceInterface650 **openInterface(io_service_t service) {
    IOCFPlugInInterface **plugin = NULL;
    IOUSBDeviceInterface650 **device = NULL;
    SInt32 score;
    if (IOCreatePlugInInterfaceForService(service, kIOUSBDeviceUserClientTypeID, kIOCFPlugInInterfaceID,
                                          &plugin, &score) != kIOReturnSuccess || !plugin) return NULL;
    (*plugin)->QueryInterface(plugin, CFUUIDGetUUIDBytes(kIOUSBDeviceInterfaceID650), (LPVOID *)&device);
    IODestroyPlugInInterface(plugin);
    return device;
}

MuxResult SelectMuxConfiguration(IOReturn *status) {
    *status = kIOReturnSuccess;
    NSMutableDictionary *match = CFBridgingRelease(IOServiceMatching("IOUSBHostDevice"));
    match[@"idVendor"] = @kAppleVendorID;
    match[@"idProduct"] = @kIPodTouch1GProductID;
    io_service_t service = IOServiceGetMatchingService(MACH_PORT_NULL, CFBridgingRetain(match));
    if (!service) return kMuxNoDevice;
    IOUSBDeviceInterface650 **device = openInterface(service);
    IOObjectRelease(service);
    if (!device) return kMuxNoDevice;

    MuxResult result = kMuxFailed;
    UInt8 count = 0, current = 0, wanted = 0;
    (*device)->GetNumberOfConfigurations(device, &count);
    (*device)->GetConfiguration(device, &current);
    for (UInt8 i = 0; i < count && !wanted; i++) {
        IOUSBConfigurationDescriptorPtr config = NULL;
        if ((*device)->GetConfigurationDescriptorPtr(device, i, &config) == kIOReturnSuccess && hasMuxInterface(config))
            wanted = config->bConfigurationValue;
    }
    if (!wanted) {
        *status = kIOReturnNotFound;
    } else if (wanted == current) {
        result = kMuxReady;
    } else {
        *status = (*device)->USBDeviceOpen(device);
        if (*status == kIOReturnExclusiveAccess) *status = (*device)->USBDeviceOpenSeize(device);
        if (*status == kIOReturnSuccess) {
            *status = (*device)->SetConfiguration(device, wanted);
            (*device)->USBDeviceClose(device);
            if (*status == kIOReturnSuccess) result = kMuxSwitched;
        }
    }
    (*device)->Release(device);
    return result;
}

#pragma mark - usbmuxd

// AMRestorableDevice drops a Restore OS that reports no ECID, as 1.x does not. These few
// requests find it through usbmuxd instead, for AMRestoreModeDeviceCreate().

#define kRestoredPort 62078

static BOOL transfer(int fd, void *buffer, size_t length, BOOL writing) {
    for (uint8_t *p = buffer; length;) {
        ssize_t n = writing ? write(fd, p, length) : read(fd, p, length);
        if (n <= 0) return NO;
        p += n;
        length -= n;
    }
    return YES;
}

static NSDictionary *readPlist(int fd, uint32_t length) {
    if (length > 1 << 20) return nil;
    NSMutableData *data = [NSMutableData dataWithLength:length];
    if (!transfer(fd, data.mutableBytes, length, NO)) return nil;
    id plist = [NSPropertyListSerialization propertyListWithData:data options:0 format:NULL error:nil];
    return [plist isKindOfClass:NSDictionary.class] ? plist : nil;
}

static NSData *xml(NSDictionary *plist) {
    return [NSPropertyListSerialization dataWithPropertyList:plist format:NSPropertyListXMLFormat_v1_0 options:0 error:nil];
}

static NSDictionary *muxRequest(int fd, NSDictionary *request) {
    NSMutableDictionary *message = [request mutableCopy];
    message[@"ClientVersionString"] = message[@"ProgName"] = @"restore114";
    NSData *body = xml(message);
    uint32_t header[4] = {(uint32_t)(sizeof header + body.length), 1, 8, 1}; // length, version, plist, tag
    if (!transfer(fd, header, sizeof header, YES) || !transfer(fd, (void *)body.bytes, body.length, YES) ||
        !transfer(fd, header, sizeof header, NO) || header[0] < sizeof header) return nil;
    return readPlist(fd, header[0] - sizeof header);
}

static int openMux(void) {
    struct sockaddr_un address = {.sun_family = AF_UNIX, .sun_path = "/var/run/usbmuxd"};
    struct timeval timeout = {.tv_sec = 5};
    int on = 1, fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return -1;
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof timeout);
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof timeout);
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof on);
    if (connect(fd, (struct sockaddr *)&address, sizeof address) == 0) return fd;
    close(fd);
    return -1;
}

static NSDictionary *queryType(uint32_t deviceID) {
    int fd = openMux();
    if (fd < 0) return nil;
    NSDictionary *reply = muxRequest(fd, @{@"MessageType": @"Connect", @"DeviceID": @(deviceID),
                                           @"PortNumber": @(htons(kRestoredPort))});
    NSDictionary *type = nil;
    if (reply && [reply[@"Number"] intValue] == 0) {
        NSData *body = xml(@{@"Request": @"QueryType", @"Label": @"restore114"});
        uint32_t length = htonl((uint32_t)body.length);
        if (transfer(fd, &length, sizeof length, YES) && transfer(fd, (void *)body.bytes, body.length, YES) &&
            transfer(fd, &length, sizeof length, NO)) type = readPlist(fd, ntohl(length));
    }
    close(fd);
    return type;
}

uint32_t FindRestoreOS(uint32_t location, uint32_t *foundLocation) {
    int fd = openMux();
    if (fd < 0) return 0;
    NSDictionary *list = muxRequest(fd, @{@"MessageType": @"ListDevices"});
    close(fd);
    for (NSDictionary *entry in list[@"DeviceList"]) {
        NSDictionary *properties = entry[@"Properties"];
        uint32_t where = [properties[@"LocationID"] unsignedIntValue], deviceID = [entry[@"DeviceID"] unsignedIntValue];
        if ([properties[@"ProductID"] intValue] != kIPodTouch1GProductID || (location && where != location)) continue;
        NSDictionary *type = queryType(deviceID);
        if (![type[@"Type"] isEqual:@"com.apple.mobile.restored"] ||
            ![type[@"HardwareModel"] isEqual:@"N45AP"]) continue;
        if (foundLocation) *foundLocation = where;
        return deviceID;
    }
    return 0;
}
