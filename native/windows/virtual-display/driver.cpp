// SPDX-License-Identifier: Apache-2.0
#include <ntstatus.h>
#define WIN32_NO_STATUS
#include <windows.h>
#include <sddl.h>
#include <wdf.h>
#include <d3d11.h>
#include <dxgi1_4.h>
#include <iddcx.h>
#include <TraceLoggingProvider.h>
#include <winmeta.h>

#include "mode.h"

TRACELOGGING_DEFINE_PROVIDER(
    trace_provider, "KubeDesk.VirtualDisplay",
    (0x16a871a8, 0x7493, 0x4746, 0xb1, 0x69, 0x8f, 0xf6, 0x61, 0x32, 0xeb, 0x47));

namespace {
using namespace display;

void trace_failure(const char* step, ULONG status, const char* kind) {
    TraceLoggingWrite(trace_provider, "Failure",
                      TraceLoggingLevel(WINEVENT_LEVEL_ERROR), TraceLoggingString(step, "Step"),
                      TraceLoggingHexUInt32(status, "Status"), TraceLoggingString(kind, "StatusKind"));
}

NTSTATUS trace_nt_failure(const char* step, NTSTATUS status) {
    if (!NT_SUCCESS(status)) {
        trace_failure(step, static_cast<ULONG>(status), "NTSTATUS");
    }
    return status;
}

bool trace_hresult_failure(const char* step, HRESULT status) {
    if (SUCCEEDED(status)) {
        return false;
    }
    trace_failure(step, static_cast<ULONG>(status), "HRESULT");
    return true;
}

NTSTATUS trace_initialization(const char* step, NTSTATUS status) {
    if (!NT_SUCCESS(status)) {
        return trace_nt_failure(step, status);
    }
    TraceLoggingWrite(trace_provider, "InitializationStep",
                      TraceLoggingLevel(WINEVENT_LEVEL_INFO), TraceLoggingString(step, "Step"),
                      TraceLoggingHexUInt32(static_cast<ULONG>(status), "Status"));
    return status;
}

constexpr GUID interface_id = {0xcb314ef3, 0x3543, 0x4a40,
                               {0xa6, 0xfc, 0xaf, 0xfa, 0x68, 0x8d, 0x1e, 0x09}};
constexpr wchar_t control_name[] = L"Control";
constexpr ULONG ioctl(unsigned operation) {
    return CTL_CODE(FILE_DEVICE_UNKNOWN, operation, METHOD_BUFFERED,
                    FILE_READ_ACCESS | FILE_WRITE_ACCESS);
}
constexpr auto add_monitor = ioctl(0x800);
constexpr auto remove_monitor = ioctl(0x801);
constexpr auto resize_monitor = ioctl(0x802);
constexpr auto list_monitors = ioctl(0x803);

struct Slot {
    IDDCX_MONITOR monitor;
    WDFFILEOBJECT owner;
    Endpoint endpoint;
};

struct Device {
    SRWLOCK lock;
    IDDCX_ADAPTER adapter;
    Slot slots[slot_count];
};

struct Adapter {
    LONG ready;
};

struct Monitor {
    Mode mode;
    IDDCX_SWAPCHAIN chain;
    HANDLE available;
    HANDLE stop;
    HANDLE thread;
    LUID render_adapter;
};

struct Client {
    bool allowed;
};

template <typename T>
struct ComObject {
    T* value = nullptr;
    ~ComObject() {
        if (value) {
            value->Release();
        }
    }
    T* operator->() const { return value; }
};

WDF_DECLARE_CONTEXT_TYPE_WITH_NAME(Device, device_context);
WDF_DECLARE_CONTEXT_TYPE_WITH_NAME(Adapter, adapter_context);
WDF_DECLARE_CONTEXT_TYPE_WITH_NAME(Monitor, monitor_context);
WDF_DECLARE_CONTEXT_TYPE_WITH_NAME(Client, client_context);

class DeviceLock {
public:
    explicit DeviceLock(Device* device) : lock_(&device->lock) { AcquireSRWLockExclusive(lock_); }
    ~DeviceLock() { ReleaseSRWLockExclusive(lock_); }
    DeviceLock(const DeviceLock&) = delete;
    DeviceLock& operator=(const DeviceLock&) = delete;
private:
    SRWLOCK* lock_;
};

DISPLAYCONFIG_VIDEO_SIGNAL_INFO signal(Mode mode, UINT divider) {
    DISPLAYCONFIG_VIDEO_SIGNAL_INFO info = {};
    info.pixelRate = clock(mode);
    info.hSyncFreq = {vertical(mode) * mode.hz, 1};
    info.vSyncFreq = {mode.hz, 1};
    info.activeSize = {mode.width, mode.height};
    info.totalSize = {horizontal(mode), vertical(mode)};
    info.AdditionalSignalInfo.videoStandard = 255;  // D3DKMDT_VSS_OTHER
    info.AdditionalSignalInfo.vSyncFreqDivider = divider;
    info.scanLineOrdering = DISPLAYCONFIG_SCANLINE_ORDERING_PROGRESSIVE;
    return info;
}

Mode description_mode(const IDDCX_MONITOR_DESCRIPTION& description) {
    Mode mode = {};
    if (description.Type == IDDCX_MONITOR_DESCRIPTION_TYPE_EDID) {
        if (read_edid(static_cast<const uint8_t*>(description.pData), description.DataSize, mode)) {
            return mode;
        }
    }
    return {};
}

EVT_IDD_CX_PARSE_MONITOR_DESCRIPTION parse_description;
NTSTATUS parse_description(const IDARG_IN_PARSEMONITORDESCRIPTION* input,
                           IDARG_OUT_PARSEMONITORDESCRIPTION* output) {
    const auto mode = description_mode(input->MonitorDescription);
    if (!valid(mode)) {
        return trace_nt_failure("EvtIddCxParseMonitorDescription", STATUS_INVALID_PARAMETER);
    }
    output->MonitorModeBufferOutputCount = 1;
    output->PreferredMonitorModeIdx = 0;
    if (input->MonitorModeBufferInputCount) {
        input->pMonitorModes[0] = {sizeof(IDDCX_MONITOR_MODE),
                                  IDDCX_MONITOR_MODE_ORIGIN_MONITORDESCRIPTOR, signal(mode, 0)};
    }
    return STATUS_SUCCESS;
}

EVT_IDD_CX_MONITOR_GET_DEFAULT_DESCRIPTION_MODES default_description_modes;
NTSTATUS default_description_modes(IDDCX_MONITOR object,
                                   const IDARG_IN_GETDEFAULTDESCRIPTIONMODES* input,
                                   IDARG_OUT_GETDEFAULTDESCRIPTIONMODES* output) {
    output->DefaultMonitorModeBufferOutputCount = 1;
    output->PreferredMonitorModeIdx = 0;
    if (input->DefaultMonitorModeBufferInputCount != 0) {
        const auto mode = monitor_context(object)->mode;
        input->pDefaultMonitorModes[0] = {sizeof(IDDCX_MONITOR_MODE),
                                         IDDCX_MONITOR_MODE_ORIGIN_DRIVER, signal(mode, 0)};
    }
    return STATUS_SUCCESS;
}

EVT_IDD_CX_MONITOR_QUERY_TARGET_MODES query_modes;
NTSTATUS query_modes(IDDCX_MONITOR object, const IDARG_IN_QUERYTARGETMODES* input,
                     IDARG_OUT_QUERYTARGETMODES* output) {
    const auto& description = input->MonitorDescription;
    const auto mode = description.DataSize == 0 && !description.pData
                          ? monitor_context(object)->mode
                          : description_mode(description);
    if (!valid(mode)) {
        return trace_nt_failure("EvtIddCxMonitorQueryTargetModes", STATUS_INVALID_PARAMETER);
    }
    output->TargetModeBufferOutputCount = 1;
    if (input->TargetModeBufferInputCount) {
        auto& target = input->pTargetModes[0];
        target = {};
        target.Size = sizeof(target);
        target.RequiredBandwidth = clock(mode);
        target.TargetVideoSignalInfo.targetVideoSignalInfo = signal(mode, 1);
    }
    return STATUS_SUCCESS;
}

void consume_frames(const Monitor& monitor) {
    ComObject<IDXGIFactory4> factory;
    ComObject<IDXGIAdapter> adapter;
    ComObject<ID3D11Device> d3d;
    ComObject<IDXGIDevice> dxgi;
    if (trace_hresult_failure("CreateDXGIFactory1", CreateDXGIFactory1(IID_PPV_ARGS(&factory.value))) ||
        trace_hresult_failure("EnumAdapterByLuid",
                              factory->EnumAdapterByLuid(monitor.render_adapter,
                                                         IID_PPV_ARGS(&adapter.value))) ||
        trace_hresult_failure("D3D11CreateDevice",
                              D3D11CreateDevice(adapter.value, D3D_DRIVER_TYPE_UNKNOWN, nullptr,
                                                D3D11_CREATE_DEVICE_BGRA_SUPPORT, nullptr, 0,
                                                D3D11_SDK_VERSION, &d3d.value, nullptr, nullptr)) ||
        trace_hresult_failure("QueryInterface(IDXGIDevice)",
                              d3d->QueryInterface(IID_PPV_ARGS(&dxgi.value)))) {
        return;
    }
    IDARG_IN_SWAPCHAINSETDEVICE args = {dxgi.value};
    if (trace_hresult_failure("IddCxSwapChainSetDevice",
                              IddCxSwapChainSetDevice(monitor.chain, &args))) {
        return;
    }
    const HANDLE events[] = {monitor.stop, monitor.available};
    DWORD stop_wait;
    while ((stop_wait = WaitForSingleObject(monitor.stop, 0)) == WAIT_TIMEOUT) {
        IDARG_OUT_RELEASEANDACQUIREBUFFER frame = {};
        const auto status = IddCxSwapChainReleaseAndAcquireBuffer(monitor.chain, &frame);
        if (status == E_PENDING) {
            const auto surface_wait = WaitForMultipleObjects(ARRAYSIZE(events), events, FALSE, INFINITE);
            if (surface_wait == WAIT_FAILED) {
                trace_failure("SwapChain/WaitForMultipleObjects", GetLastError(), "Win32");
            }
            if (surface_wait != WAIT_OBJECT_0 + 1) {
                break;
            }
            continue;
        }
        if (trace_hresult_failure("IddCxSwapChainReleaseAndAcquireBuffer", status)) {
            break;
        }
        frame.MetaData.pSurface->Release();
        if (trace_hresult_failure("IddCxSwapChainFinishedProcessingFrame",
                                  IddCxSwapChainFinishedProcessingFrame(monitor.chain))) {
            break;
        }
    }
    if (stop_wait == WAIT_FAILED) {
        trace_failure("SwapChain/WaitForSingleObject", GetLastError(), "Win32");
    }
}

DWORD WINAPI run_consumer(void* context) {
    auto& monitor = *static_cast<Monitor*>(context);
    consume_frames(monitor);
    WdfObjectDelete(monitor.chain);
    return 0;
}

void stop_consumer(Monitor& monitor) {
    if (monitor.thread) {
        if (!SetEvent(monitor.stop)) {
            trace_failure("StopSwapChain/SetEvent", GetLastError(), "Win32");
        }
        if (WaitForSingleObject(monitor.thread, INFINITE) == WAIT_FAILED) {
            trace_failure("StopSwapChain/WaitForSingleObject", GetLastError(), "Win32");
        }
        CloseHandle(monitor.thread);
        CloseHandle(monitor.stop);
        monitor.thread = nullptr;
    }
}

EVT_IDD_CX_MONITOR_ASSIGN_SWAPCHAIN assign_swapchain;
NTSTATUS assign_swapchain(IDDCX_MONITOR object, const IDARG_IN_SETSWAPCHAIN* args) {
    auto& monitor = *monitor_context(object);
    stop_consumer(monitor);
    monitor.chain = args->hSwapChain;
    monitor.available = args->hNextSurfaceAvailable;
    monitor.render_adapter = args->RenderAdapterLuid;
    monitor.stop = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    if (!monitor.stop) {
        trace_failure("EvtIddCxMonitorAssignSwapChain/CreateEventW", GetLastError(), "Win32");
        return STATUS_GRAPHICS_INDIRECT_DISPLAY_ABANDON_SWAPCHAIN;
    }
    monitor.thread = CreateThread(nullptr, 0, run_consumer, &monitor, 0, nullptr);
    if (!monitor.thread) {
        trace_failure("EvtIddCxMonitorAssignSwapChain/CreateThread", GetLastError(), "Win32");
        CloseHandle(monitor.stop);
        return STATUS_GRAPHICS_INDIRECT_DISPLAY_ABANDON_SWAPCHAIN;
    }
    return STATUS_SUCCESS;
}

EVT_IDD_CX_MONITOR_UNASSIGN_SWAPCHAIN unassign_swapchain;
NTSTATUS unassign_swapchain(IDDCX_MONITOR monitor) {
    stop_consumer(*monitor_context(monitor));
    return STATUS_SUCCESS;
}

EVT_WDF_OBJECT_CONTEXT_CLEANUP cleanup_monitor;
void cleanup_monitor(WDFOBJECT monitor) { stop_consumer(*monitor_context(monitor)); }

NTSTATUS arrive(Device& device, Slot& slot, WDFFILEOBJECT owner, Record record) {
    auto edid = make_edid(record);
    IDDCX_MONITOR_INFO info = {};
    info.Size = sizeof(info);
    info.MonitorType = DISPLAYCONFIG_OUTPUT_TECHNOLOGY_INDIRECT_WIRED;
    info.ConnectorIndex = record.slot - 1;
    info.MonitorDescription =
        {sizeof(IDDCX_MONITOR_DESCRIPTION), IDDCX_MONITOR_DESCRIPTION_TYPE_EDID, edid.size, edid.bytes};
    info.MonitorContainerId = {0xae655cdf, 0x487c, 0x4a9b,
                               {0xa4, 0xce, 0x78, 0xdc, 0xc0, 0x1f, 0x3d,
                                static_cast<uint8_t>(record.slot)}};

    WDF_OBJECT_ATTRIBUTES attributes;
    WDF_OBJECT_ATTRIBUTES_INIT_CONTEXT_TYPE(&attributes, Monitor);
    attributes.EvtCleanupCallback = cleanup_monitor;
    const IDARG_IN_MONITORCREATE input = {&attributes, &info};
    IDARG_OUT_MONITORCREATE created = {};
    auto status = IddCxMonitorCreate(device.adapter, &input, &created);
    if (!NT_SUCCESS(status)) {
        return trace_nt_failure("IddCxMonitorCreate", status);
    }
    monitor_context(created.MonitorObject)->mode = record.mode;
    IDARG_OUT_MONITORARRIVAL arrived = {};
    status = IddCxMonitorArrival(created.MonitorObject, &arrived);
    if (!NT_SUCCESS(status)) {
        trace_nt_failure("IddCxMonitorArrival", status);
        WdfObjectDelete(created.MonitorObject);
        return status;
    }
    slot = {created.MonitorObject, owner, {{version, record}, arrived.OsAdapterLuid.LowPart,
                                          arrived.OsAdapterLuid.HighPart, arrived.OsTargetId}};
    return STATUS_SUCCESS;
}

NTSTATUS depart(Slot& slot) {
    const auto status = IddCxMonitorDeparture(slot.monitor);
    if (NT_SUCCESS(status)) {
        slot = {};
    }
    return trace_nt_failure("IddCxMonitorDeparture", status);
}

template <typename T>
NTSTATUS output_buffer(WDFREQUEST request, void** buffer) {
    return WdfRequestRetrieveOutputBuffer(request, sizeof(T), buffer, nullptr);
}

NTSTATUS control(Device& device, WDFREQUEST request, size_t input_size, ULONG code,
                 ULONG_PTR& written) {
    const auto owner = WdfRequestGetFileObject(request);
    if (!owner || !client_context(owner)->allowed) {
        return STATUS_ACCESS_DENIED;
    }
    const DeviceLock lock(&device);
    if (!device.adapter ||
        InterlockedCompareExchange(&adapter_context(device.adapter)->ready, 0, 0) == 0) {
        return STATUS_DEVICE_NOT_READY;
    }
    // Retry a departure that failed during file cleanup. Live handles always retain ownership.
    for (auto& slot : device.slots) {
        if (slot.monitor && !slot.owner) {
            depart(slot);
        }
    }
    if (code == list_monitors && input_size == 0) {
        void* buffer = nullptr;
        const auto status = output_buffer<Inventory>(request, &buffer);
        if (!NT_SUCCESS(status)) {
            return status;
        }
        auto& list = *static_cast<Inventory*>(buffer);
        list = {version, {}};
        for (uint32_t i = 0; i < slot_count; ++i) {
            list.displays[i] = device.slots[i].endpoint.packet.display;
        }
        written = sizeof(list);
        return STATUS_SUCCESS;
    }
    if (code != add_monitor && code != remove_monitor && code != resize_monitor) {
        return STATUS_INVALID_DEVICE_REQUEST;
    }
    if (input_size != sizeof(Packet)) {
        return STATUS_INVALID_PARAMETER;
    }
    void* buffer = nullptr;
    auto status = WdfRequestRetrieveInputBuffer(request, sizeof(Packet), &buffer, nullptr);
    if (!NT_SUCCESS(status)) {
        return status;
    }
    auto packet = *static_cast<const Packet*>(buffer);
    auto& record = packet.display;
    if (packet.version != version || record.slot > slot_count ||
        (record.slot == 0 && code != add_monitor) ||
        (code != remove_monitor && !valid(record.mode))) {
        return STATUS_INVALID_PARAMETER;
    }
    if (record.slot == 0) {
        for (uint32_t i = 0; i < slot_count; ++i) {
            if (!device.slots[i].monitor) {
                record.slot = i + 1;
                break;
            }
        }
        if (record.slot == 0) {
            return STATUS_QUOTA_EXCEEDED;
        }
    }
    auto& slot = device.slots[record.slot - 1];
    if (code == add_monitor && slot.monitor) {
        return STATUS_QUOTA_EXCEEDED;
    }
    if (code != add_monitor && (!slot.monitor || slot.owner != owner)) {
        return STATUS_NOT_FOUND;
    }
    if (code == remove_monitor) {
        return depart(slot);
    }

    void* output = nullptr;
    status = output_buffer<Endpoint>(request, &output);
    if (!NT_SUCCESS(status)) {
        return status;
    }
    const auto previous = slot.endpoint.packet.display;
    if (code == resize_monitor) {
        if (previous.mode.width == record.mode.width && previous.mode.height == record.mode.height &&
            previous.mode.hz == record.mode.hz) {
            *static_cast<Endpoint*>(output) = slot.endpoint;
            written = sizeof(Endpoint);
            return STATUS_SUCCESS;
        }
        status = depart(slot);
        if (!NT_SUCCESS(status)) {
            return status;
        }
    }
    status = arrive(device, slot, owner, record);
    if (NT_SUCCESS(status)) {
        *static_cast<Endpoint*>(output) = slot.endpoint;
        written = sizeof(Endpoint);
    } else if (previous.slot) {
        arrive(device, slot, owner, previous);
    }
    return status;
}

EVT_IDD_CX_DEVICE_IO_CONTROL device_control;
void device_control(WDFDEVICE object, WDFREQUEST request, size_t, size_t input_size, ULONG code) {
    ULONG_PTR written = 0;
    const auto status = control(*device_context(object), request, input_size, code, written);
    WdfRequestCompleteWithInformation(
        request, trace_nt_failure("EvtIddCxDeviceIoControl", status), written);
}

EVT_WDF_REQUEST_IMPERSONATE check_client;
void check_client(WDFREQUEST, void* context) {
    HANDLE token;
    if (!OpenThreadToken(GetCurrentThread(), TOKEN_QUERY, TRUE, &token)) {
        trace_failure("OpenThreadToken", GetLastError(), "Win32");
        return;
    }
    PSECURITY_DESCRIPTOR descriptor;
    // The graphics stack keeps its normal access. This descriptor gates the control interface.
    if (ConvertStringSecurityDescriptorToSecurityDescriptorW(
            L"O:SYG:SYD:P(A;;GA;;;SY)(A;;GA;;;BA)", SDDL_REVISION_1, &descriptor, nullptr)) {
        GENERIC_MAPPING mapping = {FILE_GENERIC_READ, FILE_GENERIC_WRITE,
                                   FILE_GENERIC_EXECUTE, FILE_ALL_ACCESS};
        PRIVILEGE_SET privileges = {};
        DWORD size = sizeof(privileges), granted = 0;
        BOOL allowed = FALSE;
        if (AccessCheck(descriptor, token, FILE_READ_DATA | FILE_WRITE_DATA, &mapping,
                        &privileges, &size, &granted, &allowed)) {
            static_cast<Client*>(context)->allowed = allowed != FALSE;
            if (!allowed) {
                trace_failure("ControlAccessCheck", GetLastError(), "Win32");
            }
        } else {
            trace_failure("AccessCheck", GetLastError(), "Win32");
        }
        LocalFree(descriptor);
    }
    CloseHandle(token);
}

EVT_WDF_DEVICE_FILE_CREATE open_file;
void open_file(WDFDEVICE, WDFREQUEST request, WDFFILEOBJECT file) {
    const auto name = file ? WdfFileObjectGetFileName(file) : nullptr;
    constexpr wchar_t reference[] = L"\\Control";
    constexpr int length = ARRAYSIZE(reference) - 1;
    if (!name || name->Length != length * sizeof(wchar_t) ||
        CompareStringOrdinal(name->Buffer, length, reference, length, TRUE) != CSTR_EQUAL) {
        WdfRequestComplete(request, STATUS_SUCCESS);
        return;
    }
    const auto client = client_context(file);
    TraceLoggingWrite(trace_provider, "ControlOpen", TraceLoggingLevel(WINEVENT_LEVEL_INFO));
    const auto status = WdfRequestImpersonate(request, SecurityIdentification, check_client, client);
    trace_nt_failure("WdfRequestImpersonate", status);
    WdfRequestComplete(request, NT_SUCCESS(status) && client->allowed ? STATUS_SUCCESS
                                                                      : STATUS_ACCESS_DENIED);
}

EVT_WDF_FILE_CLEANUP cleanup_file;
void cleanup_file(WDFFILEOBJECT file) {
    if (!client_context(file)->allowed) {
        return;
    }
    auto& device = *device_context(WdfFileObjectGetDevice(file));
    const DeviceLock lock(&device);
    for (auto& slot : device.slots) {
        if (slot.owner == file) {
            slot.owner = nullptr;
            depart(slot);
        }
    }
}

EVT_IDD_CX_ADAPTER_INIT_FINISHED adapter_ready;
NTSTATUS adapter_ready(IDDCX_ADAPTER adapter, const IDARG_IN_ADAPTER_INIT_FINISHED* args) {
    if (NT_SUCCESS(args->AdapterInitStatus)) {
        InterlockedExchange(&adapter_context(adapter)->ready, 1);
    }
    trace_initialization("EvtIddCxAdapterInitFinished", args->AdapterInitStatus);
    return STATUS_SUCCESS;
}

EVT_IDD_CX_ADAPTER_COMMIT_MODES commit_modes;
NTSTATUS commit_modes(IDDCX_ADAPTER, const IDARG_IN_COMMITMODES*) { return STATUS_SUCCESS; }

EVT_WDF_DEVICE_D0_ENTRY start_device;
NTSTATUS start_device(WDFDEVICE object, WDF_POWER_DEVICE_STATE) {
    auto& device = *device_context(object);
    const DeviceLock lock(&device);
    if (device.adapter) {
        return STATUS_SUCCESS;
    }
    IDDCX_ENDPOINT_VERSION endpoint_version = {};
    endpoint_version.Size = sizeof(endpoint_version);
    endpoint_version.MajorVer = 1;
    IDDCX_ADAPTER_CAPS caps = {};
    caps.Size = sizeof(caps);
    caps.Flags = IDDCX_ADAPTER_FLAGS_USE_SMALLEST_MODE;
    caps.MaxMonitorsSupported = slot_count;
    caps.MaxDisplayPipelineRate = slot_count * clock({2400, 3840, 144});
    caps.EndPointDiagnostics.Size = sizeof(caps.EndPointDiagnostics);
    caps.EndPointDiagnostics.TransmissionType = IDDCX_TRANSMISSION_TYPE_WIRED_OTHER;
    caps.EndPointDiagnostics.pEndPointFriendlyName = L"KubeDesk Virtual Display";
    caps.EndPointDiagnostics.pEndPointModelName = L"Virtual Display Adapter";
    caps.EndPointDiagnostics.pEndPointManufacturerName = L"KubeDesk";
    caps.EndPointDiagnostics.pHardwareVersion = &endpoint_version;
    caps.EndPointDiagnostics.pFirmwareVersion = &endpoint_version;
    caps.EndPointDiagnostics.GammaSupport = IDDCX_FEATURE_IMPLEMENTATION_NONE;
    WDF_OBJECT_ATTRIBUTES attributes;
    WDF_OBJECT_ATTRIBUTES_INIT_CONTEXT_TYPE(&attributes, Adapter);
    const IDARG_IN_ADAPTER_INIT args = {object, &caps, &attributes};
    IDARG_OUT_ADAPTER_INIT result = {};
    const auto status = trace_initialization("IddCxAdapterInitAsync",
                                            IddCxAdapterInitAsync(&args, &result));
    if (NT_SUCCESS(status)) {
        device.adapter = result.AdapterObject;
    }
    return status;
}

EVT_WDF_DEVICE_RELEASE_HARDWARE release_device;
NTSTATUS release_device(WDFDEVICE object, WDFCMRESLIST) {
    auto& device = *device_context(object);
    const DeviceLock lock(&device);
    for (auto& slot : device.slots) {
        slot = {};
    }
    device.adapter = nullptr;
    return STATUS_SUCCESS;
}

EVT_WDF_DRIVER_DEVICE_ADD add_device;
NTSTATUS add_device(WDFDRIVER, PWDFDEVICE_INIT init) {
    trace_initialization("EvtDriverDeviceAdd", STATUS_SUCCESS);
    WDF_PNPPOWER_EVENT_CALLBACKS power;
    WDF_PNPPOWER_EVENT_CALLBACKS_INIT(&power);
    power.EvtDeviceD0Entry = start_device;
    power.EvtDeviceReleaseHardware = release_device;
    WdfDeviceInitSetPnpPowerEventCallbacks(init, &power);
    WDF_FILEOBJECT_CONFIG file;
    WDF_FILEOBJECT_CONFIG_INIT(&file, open_file, nullptr, cleanup_file);
    WDF_OBJECT_ATTRIBUTES file_attributes;
    WDF_OBJECT_ATTRIBUTES_INIT_CONTEXT_TYPE(&file_attributes, Client);
    file_attributes.SynchronizationScope = WdfSynchronizationScopeNone;
    file_attributes.ExecutionLevel = WdfExecutionLevelPassive;
    WdfDeviceInitSetFileObjectConfig(init, &file, &file_attributes);

    IDD_CX_CLIENT_CONFIG config;
    IDD_CX_CLIENT_CONFIG_INIT(&config);
    config.EvtIddCxDeviceIoControl = device_control;
    config.EvtIddCxAdapterInitFinished = adapter_ready;
    config.EvtIddCxAdapterCommitModes = commit_modes;
    config.EvtIddCxParseMonitorDescription = parse_description;
    config.EvtIddCxMonitorGetDefaultDescriptionModes = default_description_modes;
    config.EvtIddCxMonitorQueryTargetModes = query_modes;
    config.EvtIddCxMonitorAssignSwapChain = assign_swapchain;
    config.EvtIddCxMonitorUnassignSwapChain = unassign_swapchain;
    TraceLoggingWrite(trace_provider, "IddCxClientConfig", TraceLoggingLevel(WINEVENT_LEVEL_INFO),
                      TraceLoggingUInt32(config.Size, "ConfigSize"),
                      TraceLoggingUInt32(IDDCX_VERSION_MINOR, "IddCxTargetMinor"),
                      TraceLoggingUInt32(IDDCX_MINIMUM_VERSION_REQUIRED, "IddCxMinimumMinor"),
                      TraceLoggingUInt32(UMDF_VERSION_MINOR, "UmdfTargetMinor"));
    auto status = trace_initialization("IddCxDeviceInitConfig", IddCxDeviceInitConfig(init, &config));
    if (!NT_SUCCESS(status)) {
        return status;
    }
    WDF_OBJECT_ATTRIBUTES attributes;
    WDF_OBJECT_ATTRIBUTES_INIT_CONTEXT_TYPE(&attributes, Device);
    WDFDEVICE device;
    status = trace_initialization("WdfDeviceCreate", WdfDeviceCreate(&init, &attributes, &device));
    if (!NT_SUCCESS(status)) {
        return status;
    }
    InitializeSRWLock(&device_context(device)->lock);
    status = trace_initialization("IddCxDeviceInitialize", IddCxDeviceInitialize(device));
    if (!NT_SUCCESS(status)) {
        return status;
    }
    UNICODE_STRING reference;
    RtlInitUnicodeString(&reference, control_name);
    return trace_initialization("WdfDeviceCreateDeviceInterface",
                                WdfDeviceCreateDeviceInterface(device, &interface_id, &reference));
}

EVT_WDF_DRIVER_UNLOAD unload_driver;
void unload_driver(WDFDRIVER) { TraceLoggingUnregister(trace_provider); }
}  // namespace

extern "C" DRIVER_INITIALIZE DriverEntry;
NTSTATUS DriverEntry(PDRIVER_OBJECT driver, PUNICODE_STRING registry) {
    TraceLoggingRegister(trace_provider);
    trace_initialization("DriverEntry", STATUS_SUCCESS);
    WDF_DRIVER_CONFIG config;
    WDF_DRIVER_CONFIG_INIT(&config, add_device);
    config.EvtDriverUnload = unload_driver;
    const auto status = trace_initialization(
        "WdfDriverCreate", WdfDriverCreate(driver, registry, WDF_NO_OBJECT_ATTRIBUTES, &config,
                                          WDF_NO_HANDLE));
    if (!NT_SUCCESS(status)) {
        TraceLoggingUnregister(trace_provider);
    }
    return status;
}
