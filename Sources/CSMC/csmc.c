#include "csmc.h"
#include <string.h>

#define KERNEL_INDEX_SMC 2
#define SMC_CMD_READ_BYTES 5
#define SMC_CMD_WRITE_BYTES 6
#define SMC_CMD_READ_INDEX 8
#define SMC_CMD_READ_KEYINFO 9

static kern_return_t csmc_call(io_connect_t conn, const SMCKeyData_t *input, SMCKeyData_t *output) {
    size_t outSize = sizeof(SMCKeyData_t);
    return IOConnectCallStructMethod(conn, KERNEL_INDEX_SMC, input, sizeof(SMCKeyData_t), output, &outSize);
}

io_connect_t csmc_open(void) {
    CFMutableDictionaryRef match = IOServiceMatching("AppleSMC");
    if (!match) {
        return 0;
    }
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, match);
    if (service == 0) {
        return 0;
    }
    io_connect_t conn = 0;
    kern_return_t kr = IOServiceOpen(service, mach_task_self(), 0, &conn);
    IOObjectRelease(service);
    if (kr != kIOReturnSuccess) {
        return 0;
    }
    return conn;
}

void csmc_close(io_connect_t conn) {
    if (conn != 0) {
        IOServiceClose(conn);
    }
}

int csmc_get_key_info(io_connect_t conn, uint32_t key, SMCKeyData_keyInfo_t *outInfo) {
    if (conn == 0 || !outInfo) return -1;
    SMCKeyData_t input;
    SMCKeyData_t output;
    memset(&input, 0, sizeof(input));
    memset(&output, 0, sizeof(output));

    input.key = key;
    input.data8 = SMC_CMD_READ_KEYINFO;

    kern_return_t kr = csmc_call(conn, &input, &output);
    if (kr != kIOReturnSuccess) return (int)kr;
    if (output.result != 0) return -((int)(uint8_t)output.result);

    *outInfo = output.keyInfo;
    return 0;
}

int csmc_read_key(io_connect_t conn, uint32_t key, SMCVal_t *outVal) {
    if (conn == 0 || !outVal) return -1;
    SMCKeyData_keyInfo_t info;
    int rc = csmc_get_key_info(conn, key, &info);
    if (rc != 0) return rc;

    SMCKeyData_t input;
    SMCKeyData_t output;
    memset(&input, 0, sizeof(input));
    memset(&output, 0, sizeof(output));

    input.key = key;
    input.keyInfo.dataSize = info.dataSize;
    input.data8 = SMC_CMD_READ_BYTES;

    kern_return_t kr = csmc_call(conn, &input, &output);
    if (kr != kIOReturnSuccess) return (int)kr;
    if (output.result != 0) return -((int)(uint8_t)output.result);

    memset(outVal, 0, sizeof(*outVal));
    outVal->key = key;
    outVal->dataSize = info.dataSize;
    outVal->dataType = info.dataType;
    outVal->dataAttributes = (uint8_t)info.dataAttributes;
    uint32_t copyLen = info.dataSize <= 32 ? info.dataSize : 32;
    memcpy(outVal->bytes, output.bytes, copyLen);
    return 0;
}

int csmc_write_key(io_connect_t conn, uint32_t key, uint32_t dataSize, const uint8_t *bytes) {
    if (conn == 0 || !bytes || dataSize == 0 || dataSize > 32) return -1;
    SMCKeyData_t input;
    SMCKeyData_t output;
    memset(&input, 0, sizeof(input));
    memset(&output, 0, sizeof(output));

    input.key = key;
    input.keyInfo.dataSize = dataSize;
    input.data8 = SMC_CMD_WRITE_BYTES;
    memcpy(input.bytes, bytes, dataSize);

    kern_return_t kr = csmc_call(conn, &input, &output);
    if (kr != kIOReturnSuccess) return (int)kr;
    if (output.result != 0) return -((int)(uint8_t)output.result);
    return 0;
}

int csmc_get_key_at_index(io_connect_t conn, uint32_t index, uint32_t *outKey) {
    if (conn == 0 || !outKey) return -1;
    SMCKeyData_t input;
    SMCKeyData_t output;
    memset(&input, 0, sizeof(input));
    memset(&output, 0, sizeof(output));

    input.data8 = SMC_CMD_READ_INDEX;
    input.data32 = index;

    kern_return_t kr = csmc_call(conn, &input, &output);
    if (kr != kIOReturnSuccess) return (int)kr;
    if (output.result != 0) return -((int)(uint8_t)output.result);

    *outKey = output.key;
    return 0;
}
