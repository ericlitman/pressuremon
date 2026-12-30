#import <CoreFoundation/CoreFoundation.h>
#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
#import <math.h>
#import <signal.h>
#import <stdint.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>
#import <time.h>

typedef struct __IOHIDEventSystemClient *IOHIDEventSystemClientRef;
typedef struct __IOHIDServiceClient *IOHIDServiceClientRef;
typedef struct __IOHIDEvent *IOHIDEventRef;
typedef double IOHIDFloat;

extern IOHIDEventSystemClientRef IOHIDEventSystemClientCreate(CFAllocatorRef allocator);
extern int IOHIDEventSystemClientSetMatching(IOHIDEventSystemClientRef client,
                                             CFDictionaryRef matching);
extern CFArrayRef IOHIDEventSystemClientCopyServices(IOHIDEventSystemClientRef client);
extern IOHIDEventRef IOHIDServiceClientCopyEvent(IOHIDServiceClientRef service,
                                                 int64_t type,
                                                 int32_t options,
                                                 int64_t depth);
extern CFStringRef IOHIDServiceClientCopyProperty(IOHIDServiceClientRef service,
                                                  CFStringRef key);
extern IOHIDFloat IOHIDEventGetFloatValue(IOHIDEventRef event, int32_t field);

typedef struct __IOReportSubscription *IOReportSubscriptionRef;

extern CFMutableDictionaryRef IOReportCopyChannelsInGroup(CFStringRef group,
                                                          CFStringRef subgroup,
                                                          uint64_t options,
                                                          uint64_t unused1,
                                                          uint64_t unused2);
extern IOReportSubscriptionRef IOReportCreateSubscription(void *self,
                                                          CFMutableDictionaryRef channels,
                                                          CFMutableDictionaryRef *subscribed,
                                                          uint64_t channelID,
                                                          CFTypeRef options);
extern CFDictionaryRef IOReportCreateSamples(IOReportSubscriptionRef subscription,
                                             CFMutableDictionaryRef subscribed,
                                             CFTypeRef options);
extern CFDictionaryRef IOReportCreateSamplesDelta(CFDictionaryRef previous,
                                                 CFDictionaryRef current,
                                                 CFTypeRef options);
extern CFStringRef IOReportChannelGetChannelName(CFDictionaryRef channel);
extern CFStringRef IOReportChannelGetUnitLabel(CFDictionaryRef channel);
extern int64_t IOReportSimpleGetIntegerValue(CFDictionaryRef channel, int32_t valueIndex);

typedef struct {
    uint8_t major;
    uint8_t minor;
    uint8_t build;
    uint8_t reserved;
    uint16_t release;
} AppleSMCVersion;

typedef struct {
    uint16_t version;
    uint16_t length;
    uint32_t cpu_limit;
    uint32_t gpu_limit;
    uint32_t memory_limit;
} AppleSMCPowerLimitData;

typedef struct {
    uint32_t data_size;
    uint32_t data_type;
    uint8_t data_attributes;
} AppleSMCKeyInfo;

typedef struct {
    uint32_t key;
    AppleSMCVersion version;
    AppleSMCPowerLimitData power_limit;
    AppleSMCKeyInfo key_info;
    uint8_t result;
    uint8_t status;
    uint8_t data8;
    uint32_t data32;
    uint8_t bytes[32];
} AppleSMCParam;

typedef struct {
    io_connect_t connection;
} AppleSMC;

_Static_assert(sizeof(AppleSMCParam) == 80, "AppleSMC parameter size changed");

enum {
    kAppleSMCSelector = 2,
    kAppleSMCReadKey = 5,
    kAppleSMCGetKeyInfo = 9,
    kAppleSMCFloatType = 0x666c7420,
    kAppleSMCFloatTypeLittleEndian = 0x20746c66,
};

enum {
    kIOHIDEventTypeTemperature = 15,
    kIOHIDEventFieldTemperature = kIOHIDEventTypeTemperature << 16,
};

static volatile sig_atomic_t should_stop = 0;

static void stop_handler(int signal_number) {
    (void)signal_number;
    should_stop = 1;
}

static uint64_t monotonic_nanoseconds(void) {
    struct timespec time;
    clock_gettime(CLOCK_MONOTONIC, &time);
    return (uint64_t)time.tv_sec * 1000000000ULL + (uint64_t)time.tv_nsec;
}

static void sleep_until(uint64_t deadline) {
    while (!should_stop) {
        uint64_t now = monotonic_nanoseconds();
        if (now >= deadline) {
            return;
        }

        uint64_t remaining = deadline - now;
        struct timespec interval = {
            .tv_sec = (time_t)(remaining / 1000000000ULL),
            .tv_nsec = (long)(remaining % 1000000000ULL),
        };
        nanosleep(&interval, NULL);
    }
}

static CFDictionaryRef thermal_matching(void) {
    int32_t page = 0xff00;
    int32_t usage = 5;
    CFStringRef keys[] = {CFSTR("PrimaryUsagePage"), CFSTR("PrimaryUsage")};
    CFNumberRef values[] = {
        CFNumberCreate(kCFAllocatorDefault, kCFNumberSInt32Type, &page),
        CFNumberCreate(kCFAllocatorDefault, kCFNumberSInt32Type, &usage),
    };
    CFDictionaryRef matching = CFDictionaryCreate(kCFAllocatorDefault,
                                                  (const void **)keys,
                                                  (const void **)values,
                                                  2,
                                                  &kCFTypeDictionaryKeyCallBacks,
                                                  &kCFTypeDictionaryValueCallBacks);
    CFRelease(values[0]);
    CFRelease(values[1]);
    return matching;
}

static double thermal_value(IOHIDServiceClientRef service) {
    IOHIDEventRef event = IOHIDServiceClientCopyEvent(service,
                                                      kIOHIDEventTypeTemperature,
                                                      0,
                                                      0);
    if (event == NULL) {
        return 0.0;
    }

    double value = IOHIDEventGetFloatValue(event, kIOHIDEventFieldTemperature);
    CFRelease(event);
    return value;
}

static int preferred_sensor_name(const char *name) {
    return strncmp(name, "PMU tdie", 8) == 0 ||
           strncmp(name, "eACC MTR Temp", 13) == 0 ||
           strncmp(name, "pACC MTR Temp", 13) == 0 ||
           strncmp(name, "SOC MTR Temp", 12) == 0 ||
           strncmp(name, "GPU MTR Temp", 12) == 0;
}

typedef struct {
    IOHIDEventSystemClientRef system;
} TemperatureSampler;

static int temperature_sampler_init(TemperatureSampler *sampler) {
    memset(sampler, 0, sizeof(*sampler));
    CFDictionaryRef matching = thermal_matching();
    sampler->system = IOHIDEventSystemClientCreate(kCFAllocatorDefault);
    if (matching == NULL || sampler->system == NULL) {
        if (matching != NULL) {
            CFRelease(matching);
        }
        if (sampler->system != NULL) {
            CFRelease(sampler->system);
            sampler->system = NULL;
        }
        return 0;
    }
    IOHIDEventSystemClientSetMatching(sampler->system, matching);
    CFRelease(matching);
    return 1;
}

static void temperature_sampler_destroy(TemperatureSampler *sampler) {
    if (sampler->system != NULL) {
        CFRelease(sampler->system);
        sampler->system = NULL;
    }
}

static int read_temperature(TemperatureSampler *sampler, double *average, double *maximum) {
    *average = 0.0;
    *maximum = 0.0;

    if (sampler->system == NULL && !temperature_sampler_init(sampler)) {
        return 0;
    }

    CFArrayRef services = IOHIDEventSystemClientCopyServices(sampler->system);

    double preferred_sum = 0.0;
    double preferred_maximum = 0.0;
    size_t preferred_count = 0;

    if (services != NULL) {
        CFIndex count = CFArrayGetCount(services);
        for (CFIndex index = 0; index < count; index++) {
            IOHIDServiceClientRef service = (IOHIDServiceClientRef)CFArrayGetValueAtIndex(services,
                                                                                         index);
            double value = thermal_value(service);
            if (!isfinite(value) || value <= 0.0) {
                continue;
            }

            CFStringRef product = IOHIDServiceClientCopyProperty(service, CFSTR("Product"));
            char name[256] = {0};
            if (product != NULL) {
                CFStringGetCString(product, name, sizeof(name), kCFStringEncodingUTF8);
                CFRelease(product);
            }

            if (preferred_sensor_name(name)) {
                preferred_sum += value;
                preferred_count++;
                if (value > preferred_maximum) {
                    preferred_maximum = value;
                }
            }
        }
        CFRelease(services);
    }
    if (preferred_count > 0) {
        *average = preferred_sum / (double)preferred_count;
        *maximum = preferred_maximum;
    }
    return preferred_count > 0;
}

static int energy_unit(const char *unit, double *joules_multiplier) {
    if (strcmp(unit, "nJ") == 0) {
        *joules_multiplier = 1e-9;
        return 1;
    }
    if (strcmp(unit, "uJ") == 0 || strcmp(unit, "µJ") == 0) {
        *joules_multiplier = 1e-6;
        return 1;
    }
    if (strcmp(unit, "mJ") == 0) {
        *joules_multiplier = 1e-3;
        return 1;
    }
    if (strcmp(unit, "J") == 0) {
        *joules_multiplier = 1.0;
        return 1;
    }
    return 0;
}

typedef struct {
    double cpu;
    double gpu;
    double ane;
    double dram;
    double soc;
    double system;
    double cpu_clusters;
    double gpu_components;
    int has_cpu;
    int has_cpu_clusters;
    int has_gpu;
    int has_gpu_components;
    int has_ane;
    int has_dram;
    int has_soc;
    int has_system;
} PowerValues;

static uint32_t apple_smc_key(const char *name) {
    return ((uint32_t)(uint8_t)name[0] << 24) |
           ((uint32_t)(uint8_t)name[1] << 16) |
           ((uint32_t)(uint8_t)name[2] << 8) |
           (uint32_t)(uint8_t)name[3];
}

static int apple_smc_call(const AppleSMC *smc,
                          const AppleSMCParam *input,
                          AppleSMCParam *output) {
    size_t output_size = sizeof(*output);
    memset(output, 0, sizeof(*output));
    IOReturn result = IOConnectCallStructMethod(smc->connection,
                                                kAppleSMCSelector,
                                                input,
                                                sizeof(*input),
                                                output,
                                                &output_size);
    return result == kIOReturnSuccess && output->result == 0;
}

static int apple_smc_open(AppleSMC *smc) {
    memset(smc, 0, sizeof(*smc));
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault,
                                                       IOServiceMatching("AppleSMC"));
    if (service == IO_OBJECT_NULL) {
        return 0;
    }

    IOReturn result = IOServiceOpen(service, mach_task_self(), 0, &smc->connection);
    IOObjectRelease(service);
    if (result != kIOReturnSuccess) {
        smc->connection = IO_OBJECT_NULL;
        return 0;
    }
    return 1;
}

static void apple_smc_close(AppleSMC *smc) {
    if (smc->connection != IO_OBJECT_NULL) {
        IOServiceClose(smc->connection);
        smc->connection = IO_OBJECT_NULL;
    }
}

static int apple_smc_float_type(uint32_t data_type) {
    return data_type == kAppleSMCFloatType || data_type == kAppleSMCFloatTypeLittleEndian;
}

static int apple_smc_read_float(const AppleSMC *smc, const char *name, double *value) {
    AppleSMCParam input = {0};
    AppleSMCParam output;
    input.key = apple_smc_key(name);
    input.data8 = kAppleSMCGetKeyInfo;
    if (!apple_smc_call(smc, &input, &output) ||
        output.key_info.data_size != sizeof(float) ||
        !apple_smc_float_type(output.key_info.data_type)) {
        return 0;
    }

    input = (AppleSMCParam){0};
    input.key = apple_smc_key(name);
    input.key_info.data_size = sizeof(float);
    input.data8 = kAppleSMCReadKey;
    if (!apple_smc_call(smc, &input, &output)) {
        return 0;
    }

    uint32_t raw = (uint32_t)output.bytes[0] |
                   ((uint32_t)output.bytes[1] << 8) |
                   ((uint32_t)output.bytes[2] << 16) |
                   ((uint32_t)output.bytes[3] << 24);
    float decoded;
    memcpy(&decoded, &raw, sizeof(decoded));
    if (!isfinite(decoded) || decoded < 0.0f) {
        return 0;
    }
    *value = decoded;
    return 1;
}

static void channel_name(CFStringRef value, char *buffer, size_t size) {
    buffer[0] = '\0';
    if (value != NULL) {
        CFStringGetCString(value, buffer, size, kCFStringEncodingUTF8);
    }
}

static void read_power_delta(CFDictionaryRef delta, double seconds, PowerValues *values) {
    memset(values, 0, sizeof(*values));
    if (seconds <= 0.0) {
        return;
    }

    CFArrayRef channels = (CFArrayRef)CFDictionaryGetValue(delta, CFSTR("IOReportChannels"));
    if (channels == NULL || CFGetTypeID(channels) != CFArrayGetTypeID()) {
        return;
    }

    CFIndex count = CFArrayGetCount(channels);
    for (CFIndex index = 0; index < count; index++) {
        CFDictionaryRef channel = (CFDictionaryRef)CFArrayGetValueAtIndex(channels, index);
        char name[256];
        char unit[32];
        channel_name(IOReportChannelGetChannelName(channel), name, sizeof(name));
        channel_name(IOReportChannelGetUnitLabel(channel), unit, sizeof(unit));

        double multiplier = 0.0;
        if (!energy_unit(unit, &multiplier)) {
            continue;
        }

        int64_t raw = IOReportSimpleGetIntegerValue(channel, 0);
        if (raw < 0) {
            continue;
        }
        double watts = (double)raw * multiplier;
        watts /= seconds;

        if (strstr(name, "CPU Energy") != NULL) {
            values->cpu += watts;
            values->has_cpu = 1;
        } else if (strcmp(name, "EACC_CPU") == 0 ||
                   strcmp(name, "PACC0_CPU") == 0 ||
                   strcmp(name, "PACC1_CPU") == 0) {
            values->cpu_clusters += watts;
            values->has_cpu_clusters = 1;
        } else if (strstr(name, "GPU Energy") != NULL) {
            values->gpu += watts;
            values->has_gpu = 1;
        } else if (strncmp(name, "GPU", 3) == 0) {
            values->gpu_components += watts;
            values->has_gpu_components = 1;
        } else if (strncmp(name, "ANE", 3) == 0) {
            values->ane += watts;
            values->has_ane = 1;
        } else if (strncmp(name, "DRAM", 4) == 0) {
            values->dram += watts;
            values->has_dram = 1;
        }
    }

    if (!values->has_cpu && values->has_cpu_clusters) {
        values->cpu = values->cpu_clusters;
        values->has_cpu = 1;
    }
    if (!values->has_gpu && values->has_gpu_components) {
        values->gpu = values->gpu_components;
        values->has_gpu = 1;
    }
}

static void expected_power_channels(CFMutableDictionaryRef subscribed,
                                    int *expects_ane,
                                    int *expects_dram) {
    *expects_ane = 0;
    *expects_dram = 0;
    CFArrayRef channels = (CFArrayRef)CFDictionaryGetValue(subscribed, CFSTR("IOReportChannels"));
    if (channels == NULL || CFGetTypeID(channels) != CFArrayGetTypeID()) {
        return;
    }

    CFIndex count = CFArrayGetCount(channels);
    for (CFIndex index = 0; index < count; index++) {
        CFDictionaryRef channel = (CFDictionaryRef)CFArrayGetValueAtIndex(channels, index);
        char name[256];
        char unit[32];
        channel_name(IOReportChannelGetChannelName(channel), name, sizeof(name));
        channel_name(IOReportChannelGetUnitLabel(channel), unit, sizeof(unit));
        double multiplier = 0.0;
        if (!energy_unit(unit, &multiplier)) {
            continue;
        }
        if (strncmp(name, "ANE", 3) == 0) {
            *expects_ane = 1;
        }
        if (strncmp(name, "DRAM", 4) == 0) {
            *expects_dram = 1;
        }
    }
}

typedef struct {
    IOReportSubscriptionRef subscription;
    CFMutableDictionaryRef subscribed;
    CFDictionaryRef previous;
    uint64_t previous_sample_time;
    AppleSMC smc;
    int has_smc;
    int expects_ane;
    int expects_dram;
} PowerSampler;

static int power_sampler_init(PowerSampler *sampler) {
    memset(sampler, 0, sizeof(*sampler));
    sampler->has_smc = apple_smc_open(&sampler->smc);
    CFMutableDictionaryRef channels = IOReportCopyChannelsInGroup(CFSTR("Energy Model"),
                                                                  NULL,
                                                                  0,
                                                                  0,
                                                                  0);
    if (channels == NULL) {
        return sampler->has_smc;
    }

    sampler->subscription = IOReportCreateSubscription(NULL,
                                                       channels,
                                                       &sampler->subscribed,
                                                       0,
                                                       NULL);
    CFRelease(channels);
    if (sampler->subscription == NULL || sampler->subscribed == NULL) {
        if (sampler->subscription != NULL) {
            CFRelease(sampler->subscription);
            sampler->subscription = NULL;
        }
        if (sampler->subscribed != NULL) {
            CFRelease(sampler->subscribed);
            sampler->subscribed = NULL;
        }
        return sampler->has_smc;
    }
    expected_power_channels(sampler->subscribed, &sampler->expects_ane, &sampler->expects_dram);
    return 1;
}

static void apply_apple_smc_power(const AppleSMC *smc, PowerValues *values) {
    double system = 0.0;
    double cpu = 0.0;
    int has_system = apple_smc_read_float(smc, "PSTR", &system);
    int has_cpu = apple_smc_read_float(smc, "PHPC", &cpu);
    if (has_system) {
        values->system = system;
        values->has_system = 1;
    }
    if (has_cpu) {
        values->cpu = cpu;
        values->has_cpu = 1;
    }
}

static void compute_soc(PowerValues *values, int expects_ane, int expects_dram) {
    if (values->has_cpu && values->has_gpu && (!expects_ane || values->has_ane) &&
        (!expects_dram || values->has_dram)) {
        values->soc = values->cpu + values->gpu + (values->has_ane ? values->ane : 0.0) +
                      (values->has_dram ? values->dram : 0.0);
        values->has_soc = 1;
    }
}

static int power_sampler_sample(PowerSampler *sampler, PowerValues *values) {
    if (sampler->subscription == NULL) {
        memset(values, 0, sizeof(*values));
        if (!sampler->has_smc) {
            return 0;
        }
        apply_apple_smc_power(&sampler->smc, values);
        return values->has_cpu || values->has_system;
    }

    CFDictionaryRef current = IOReportCreateSamples(sampler->subscription,
                                                    sampler->subscribed,
                                                    NULL);
    if (current == NULL) {
        return 0;
    }
    if (sampler->previous == NULL) {
        sampler->previous = current;
        sampler->previous_sample_time = monotonic_nanoseconds();
        return 0;
    }

    uint64_t now = monotonic_nanoseconds();
    double seconds = (double)(now - sampler->previous_sample_time) / 1000000000.0;
    sampler->previous_sample_time = now;
    CFDictionaryRef delta = IOReportCreateSamplesDelta(sampler->previous, current, NULL);
    CFRelease(sampler->previous);
    sampler->previous = current;
    if (delta == NULL) {
        return 0;
    }

    read_power_delta(delta, seconds, values);
    if (sampler->has_smc) {
        apply_apple_smc_power(&sampler->smc, values);
    }
    compute_soc(values, sampler->expects_ane, sampler->expects_dram);
    CFRelease(delta);
    return values->has_cpu || values->has_gpu || values->has_ane || values->has_dram ||
           values->has_system;
}

static void power_sampler_destroy(PowerSampler *sampler) {
    if (sampler->previous != NULL) {
        CFRelease(sampler->previous);
    }
    if (sampler->subscribed != NULL) {
        CFRelease(sampler->subscribed);
    }
    if (sampler->subscription != NULL) {
        CFRelease(sampler->subscription);
    }
    apple_smc_close(&sampler->smc);
}

static int thermal_pressure(void) {
    NSProcessInfoThermalState state = [NSProcessInfo processInfo].thermalState;
    switch (state) {
        case NSProcessInfoThermalStateFair:
            return 1;
        case NSProcessInfoThermalStateSerious:
            return 2;
        case NSProcessInfoThermalStateCritical:
            return 3;
        case NSProcessInfoThermalStateNominal:
        default:
            return 0;
    }
}

static void emit_charts(int update_every) {
    printf("CHART macos.apple_silicon_temperature '' 'Apple Silicon Die Temperature' 'Celsius' 'sensors' 'macos.apple_silicon_temperature' 'line' 60000 %d\n",
           update_every);
    printf("DIMENSION soc_avg 'SoC avg' absolute 1 100\n");
    printf("DIMENSION soc_max 'SoC max' absolute 1 100\n");
    printf("CHART macos.apple_silicon_power '' 'Apple Silicon Power Draw' 'Watts' 'sensors' 'macos.apple_silicon_power' 'line' 60001 %d\n",
           update_every);
    printf("DIMENSION cpu 'CPU' absolute 1 1000\n");
    printf("DIMENSION gpu 'GPU' absolute 1 1000\n");
    printf("DIMENSION ane 'ANE' absolute 1 1000\n");
    printf("DIMENSION soc 'SoC' absolute 1 1000\n");
    printf("DIMENSION system 'System Total' absolute 1 1000\n");
    printf("CHART macos.apple_silicon_thermal_pressure '' 'Apple Silicon Thermal Pressure' 'state' 'sensors' 'macos.apple_silicon_thermal_pressure' 'line' 60002 %d\n",
           update_every);
    printf("DIMENSION state 'Pressure' absolute 1 1\n");
    fflush(stdout);
}

static void emit_begin(const char *chart, uint64_t now, uint64_t *last_ns) {
    if (*last_ns == 0) {
        printf("BEGIN %s\n", chart);
    } else {
        printf("BEGIN %s %llu\n", chart, (unsigned long long)((now - *last_ns) / 1000ULL));
    }
    *last_ns = now;
}

static int emit_sample(double average,
                       double maximum,
                       int have_temp,
                       const PowerValues *power,
                       int have_power_sample,
                       int pressure,
                       uint64_t now,
                       uint64_t *last_temp_ns,
                       uint64_t *last_power_ns,
                       uint64_t *last_thermal_ns) {
    if (have_temp) {
        emit_begin("macos.apple_silicon_temperature", now, last_temp_ns);
        printf("SET soc_avg %lld\n", (long long)llround(average * 100.0));
        printf("SET soc_max %lld\n", (long long)llround(maximum * 100.0));
        printf("END\n");
    }
    if (have_power_sample) {
        emit_begin("macos.apple_silicon_power", now, last_power_ns);
        if (power->has_cpu) {
            printf("SET cpu %lld\n", (long long)llround(power->cpu * 1000.0));
        } else {
            printf("SET cpu\n");
        }
        if (power->has_gpu) {
            printf("SET gpu %lld\n", (long long)llround(power->gpu * 1000.0));
        } else {
            printf("SET gpu\n");
        }
        if (power->has_ane) {
            printf("SET ane %lld\n", (long long)llround(power->ane * 1000.0));
        } else {
            printf("SET ane\n");
        }
        if (power->has_soc) {
            printf("SET soc %lld\n", (long long)llround(power->soc * 1000.0));
        } else {
            printf("SET soc\n");
        }
        if (power->has_system) {
            printf("SET system %lld\n", (long long)llround(power->system * 1000.0));
        } else {
            printf("SET system\n");
        }
        printf("END\n");
    }
    emit_begin("macos.apple_silicon_thermal_pressure", now, last_thermal_ns);
    printf("SET state %d\n", pressure);
    printf("END\n");
    fflush(stdout);
    return ferror(stdout) == 0;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        int update_every = 5;
        int once = 0;
        for (int index = 1; index < argc; index++) {
            if (strcmp(argv[index], "--once") == 0) {
                once = 1;
            } else {
                char *end = NULL;
                long parsed = strtol(argv[index], &end, 10);
                if (end != argv[index] && *end == '\0') {
                    update_every = (int)parsed;
                }
            }
        }
        if (update_every < 5) {
            update_every = 5;
        }

        signal(SIGPIPE, SIG_IGN);
        signal(SIGTERM, stop_handler);
        signal(SIGINT, stop_handler);
        setvbuf(stdout, NULL, _IOLBF, 0);

        PowerSampler sampler;
        int have_power = power_sampler_init(&sampler);
        if (!have_power) {
            memset(&sampler, 0, sizeof(sampler));
        }
        if (have_power) {
            PowerValues ignored;
            power_sampler_sample(&sampler, &ignored);
        }
        TemperatureSampler temperature_sampler;
        temperature_sampler_init(&temperature_sampler);

        emit_charts(update_every);
        uint64_t deadline = monotonic_nanoseconds() + 250000000ULL;
        uint64_t last_temp_ns = 0;
        uint64_t last_power_ns = 0;
        uint64_t last_thermal_ns = 0;
        int exit_status = 0;

        while (!should_stop) {
            sleep_until(deadline);
            if (should_stop) {
                break;
            }

            double average = 0.0;
            double maximum = 0.0;
            int have_temp = read_temperature(&temperature_sampler, &average, &maximum);
            PowerValues power = {0};
            int have_power_sample = have_power ? power_sampler_sample(&sampler, &power) : 0;
            uint64_t now = monotonic_nanoseconds();
            if (!emit_sample(average,
                             maximum,
                             have_temp,
                             &power,
                             have_power_sample,
                             thermal_pressure(),
                             now,
                             &last_temp_ns,
                             &last_power_ns,
                             &last_thermal_ns)) {
                exit_status = 1;
                break;
            }
            if (once) {
                break;
            }
            deadline = now + (uint64_t)update_every * 1000000000ULL;
        }

        if (have_power) {
            power_sampler_destroy(&sampler);
        }
        temperature_sampler_destroy(&temperature_sampler);
        return exit_status;
    }
}
