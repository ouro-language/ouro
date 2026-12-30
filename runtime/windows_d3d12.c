#if defined(_WIN64) && (defined(__x86_64__) || defined(_M_X64))
#define WIN32_LEAN_AND_MEAN
#define COBJMACROS
#include <windows.h>
#include <d3d12.h>
#include <dxgi1_4.h>
#include <stdint.h>
#include <string.h>

#define DX_EXPORT __declspec(dllexport)

static const GUID list_state_key = {
	0x6f35f6de, 0x294f, 0x41ae, {0x92, 0xe7, 0x1d, 0x08, 0x5a, 0x65, 0x27, 0xdc}
};

static const GUID target_heap_key = {
	0x96597588, 0xf0f0, 0x4ab3, {0x90, 0x6a, 0xf1, 0x18, 0xe2, 0xfa, 0x41, 0x1d}
};

enum list_state { LIST_RECORDING, LIST_CLOSED, LIST_SUBMITTED };
enum buffer_role { BUFFER_UPLOAD = 1, BUFFER_READBACK = 2 };

DX_EXPORT ULONG WINAPI ouro_d3d12_release(IUnknown *object)
{
	return object ? IUnknown_Release(object) : 0;
}

DX_EXPORT HRESULT WINAPI ouro_d3d12_device(UINT warp, void **out)
{
	IDXGIFactory4 *factory = NULL;
	IDXGIAdapter *adapter = NULL;
	HRESULT hr;
	if (!out) return E_POINTER;
	*out = NULL;
	if (warp > 1) return E_INVALIDARG;
	if (warp) {
		hr = CreateDXGIFactory1(&IID_IDXGIFactory4, (void **)&factory);
		if (FAILED(hr)) return hr;
		hr = IDXGIFactory4_EnumWarpAdapter(factory, &IID_IDXGIAdapter, (void **)&adapter);
		IDXGIFactory4_Release(factory);
		if (FAILED(hr)) return hr;
	}
	hr = D3D12CreateDevice((IUnknown *)adapter, D3D_FEATURE_LEVEL_11_0, &IID_ID3D12Device, out);
	if (adapter) IDXGIAdapter_Release(adapter);
	return hr;
}

DX_EXPORT HRESULT WINAPI ouro_d3d12_queue(ID3D12Device *device, void **out)
{
	D3D12_COMMAND_QUEUE_DESC desc = {0};
	if (!out) return E_POINTER;
	*out = NULL;
	if (!device) return E_POINTER;
	desc.Type = D3D12_COMMAND_LIST_TYPE_DIRECT;
	return ID3D12Device_CreateCommandQueue(device, &desc, &IID_ID3D12CommandQueue, out);
}

DX_EXPORT HRESULT WINAPI ouro_d3d12_allocator(ID3D12Device *device, void **out)
{
	if (!out) return E_POINTER;
	*out = NULL;
	if (!device) return E_POINTER;
	return ID3D12Device_CreateCommandAllocator(device, D3D12_COMMAND_LIST_TYPE_DIRECT,
		&IID_ID3D12CommandAllocator, out);
}

static HRESULT check_owner(IUnknown *expected, ID3D12DeviceChild *child)
{
	IUnknown *actual = NULL;
	HRESULT hr = ID3D12DeviceChild_GetDevice(child, &IID_IUnknown, (void **)&actual);
	if (FAILED(hr)) return hr;
	hr = actual == expected ? S_OK : E_INVALIDARG;
	IUnknown_Release(actual);
	return hr;
}

static HRESULT same_owner(ID3D12DeviceChild *first, ID3D12DeviceChild *second)
{
	IUnknown *owner = NULL;
	HRESULT hr = ID3D12DeviceChild_GetDevice(first, &IID_IUnknown, (void **)&owner);
	if (FAILED(hr)) return hr;
	hr = check_owner(owner, second);
	IUnknown_Release(owner);
	return hr;
}

static HRESULT set_list_state(ID3D12GraphicsCommandList *list, enum list_state state)
{
	return ID3D12GraphicsCommandList_SetPrivateData(list, &list_state_key, sizeof(state), &state);
}

static HRESULT require_list_state(ID3D12GraphicsCommandList *list, enum list_state expected)
{
	enum list_state actual;
	UINT size = sizeof(actual);
	HRESULT hr = ID3D12GraphicsCommandList_GetPrivateData(list, &list_state_key, &size, &actual);
	if (FAILED(hr)) return hr;
	return size == sizeof(actual) && actual == expected ? S_OK : E_UNEXPECTED;
}

DX_EXPORT HRESULT WINAPI ouro_d3d12_list(ID3D12Device *device, ID3D12CommandAllocator *allocator, void **out)
{
	ID3D12GraphicsCommandList *list = NULL;
	IUnknown *owner = NULL;
	HRESULT hr;
	if (!out) return E_POINTER;
	*out = NULL;
	if (!device || !allocator) return E_POINTER;
	hr = ID3D12Device_QueryInterface(device, &IID_IUnknown, (void **)&owner);
	if (FAILED(hr)) return hr;
	hr = check_owner(owner, (ID3D12DeviceChild *)allocator);
	IUnknown_Release(owner);
	if (FAILED(hr)) return hr;
	hr = ID3D12Device_CreateCommandList(device, 0, D3D12_COMMAND_LIST_TYPE_DIRECT, allocator,
		NULL, &IID_ID3D12GraphicsCommandList, (void **)&list);
	if (FAILED(hr)) return hr;
	hr = set_list_state(list, LIST_RECORDING);
	if (FAILED(hr)) ID3D12GraphicsCommandList_Release(list);
	else *out = list;
	return hr;
}

DX_EXPORT HRESULT WINAPI ouro_d3d12_fence(ID3D12Device *device, UINT64 initial, void **out)
{
	if (!out) return E_POINTER;
	*out = NULL;
	if (!device) return E_POINTER;
	if (initial == UINT64_MAX) return E_INVALIDARG;
	return ID3D12Device_CreateFence(device, initial, D3D12_FENCE_FLAG_NONE, &IID_ID3D12Fence, out);
}

DX_EXPORT HRESULT WINAPI ouro_d3d12_buffer(ID3D12Device *device, UINT role, UINT64 size, void **out)
{
	D3D12_HEAP_PROPERTIES heap = {0};
	D3D12_RESOURCE_DESC desc = {0};
	D3D12_RESOURCE_STATES state;
	if (!out) return E_POINTER;
	*out = NULL;
	if (!device) return E_POINTER;
	if (size == 0 || (role != BUFFER_UPLOAD && role != BUFFER_READBACK)) return E_INVALIDARG;
	heap.Type = role == BUFFER_UPLOAD ? D3D12_HEAP_TYPE_UPLOAD : D3D12_HEAP_TYPE_READBACK;
	heap.CreationNodeMask = heap.VisibleNodeMask = 1;
	desc.Dimension = D3D12_RESOURCE_DIMENSION_BUFFER;
	desc.Width = size;
	desc.Height = desc.DepthOrArraySize = desc.MipLevels = 1;
	desc.SampleDesc.Count = 1;
	desc.Layout = D3D12_TEXTURE_LAYOUT_ROW_MAJOR;
	state = role == BUFFER_UPLOAD ? D3D12_RESOURCE_STATE_GENERIC_READ : D3D12_RESOURCE_STATE_COPY_DEST;
	return ID3D12Device_CreateCommittedResource(device, &heap, D3D12_HEAP_FLAG_NONE, &desc,
		state, NULL, &IID_ID3D12Resource, out);
}

static HRESULT buffer_range(ID3D12Resource *resource, D3D12_HEAP_TYPE expected, UINT64 offset, UINT64 size)
{
	D3D12_RESOURCE_DESC desc;
	D3D12_HEAP_PROPERTIES heap;
	HRESULT hr;
	if (!resource) return E_POINTER;
	resource->lpVtbl->GetDesc(resource, &desc);
	if (desc.Dimension != D3D12_RESOURCE_DIMENSION_BUFFER || offset > desc.Width ||
	    size > desc.Width - offset) return E_INVALIDARG;
	hr = ID3D12Resource_GetHeapProperties(resource, &heap, NULL);
	if (FAILED(hr)) return hr;
	return heap.Type == expected ? S_OK : E_INVALIDARG;
}

DX_EXPORT HRESULT WINAPI ouro_d3d12_write(ID3D12Resource *dst, UINT64 offset, const void *src, UINT64 size)
{
	D3D12_RANGE empty = {0, 0}, written;
	void *mapped = NULL;
	HRESULT hr = buffer_range(dst, D3D12_HEAP_TYPE_UPLOAD, offset, size);
	if (FAILED(hr) || !size) return hr;
	if (!src) return E_POINTER;
	hr = ID3D12Resource_Map(dst, 0, &empty, &mapped);
	if (FAILED(hr)) return hr;
	memcpy((BYTE *)mapped + offset, src, (SIZE_T)size);
	written.Begin = (SIZE_T)offset;
	written.End = (SIZE_T)(offset + size);
	ID3D12Resource_Unmap(dst, 0, &written);
	return S_OK;
}

DX_EXPORT HRESULT WINAPI ouro_d3d12_read(ID3D12Resource *src, UINT64 offset, void *dst, UINT64 size)
{
	D3D12_RANGE read_range, empty = {0, 0};
	void *mapped = NULL;
	HRESULT hr = buffer_range(src, D3D12_HEAP_TYPE_READBACK, offset, size);
	if (FAILED(hr) || !size) return hr;
	if (!dst) return E_POINTER;
	read_range.Begin = (SIZE_T)offset;
	read_range.End = (SIZE_T)(offset + size);
	hr = ID3D12Resource_Map(src, 0, &read_range, &mapped);
	if (FAILED(hr)) return hr;
	memcpy(dst, (BYTE *)mapped + offset, (SIZE_T)size);
	ID3D12Resource_Unmap(src, 0, &empty);
	return S_OK;
}

DX_EXPORT HRESULT WINAPI ouro_d3d12_copy(ID3D12GraphicsCommandList *list, ID3D12Resource *dst,
	UINT64 dst_offset, ID3D12Resource *src, UINT64 src_offset, UINT64 size)
{
	HRESULT hr;
	if (!list) return E_POINTER;
	if (!size) return E_INVALIDARG;
	hr = require_list_state(list, LIST_RECORDING);
	if (FAILED(hr)) return hr;
	hr = buffer_range(dst, D3D12_HEAP_TYPE_READBACK, dst_offset, size);
	if (FAILED(hr)) return hr;
	hr = buffer_range(src, D3D12_HEAP_TYPE_UPLOAD, src_offset, size);
	if (FAILED(hr)) return hr;
	hr = same_owner((ID3D12DeviceChild *)list, (ID3D12DeviceChild *)src);
	if (FAILED(hr)) return hr;
	hr = same_owner((ID3D12DeviceChild *)list, (ID3D12DeviceChild *)dst);
	if (FAILED(hr)) return hr;
	ID3D12GraphicsCommandList_CopyBufferRegion(list, dst, dst_offset, src, src_offset, size);
	return S_OK;
}

static HRESULT create_target_view(ID3D12Device *device, ID3D12Resource *texture)
{
	D3D12_DESCRIPTOR_HEAP_DESC desc = {0};
	D3D12_CPU_DESCRIPTOR_HANDLE view;
	ID3D12DescriptorHeap *heap = NULL;
	HRESULT hr;
	desc.Type = D3D12_DESCRIPTOR_HEAP_TYPE_RTV;
	desc.NumDescriptors = 1;
	hr = ID3D12Device_CreateDescriptorHeap(device, &desc, &IID_ID3D12DescriptorHeap, (void **)&heap);
	if (FAILED(hr)) return hr;
	heap->lpVtbl->GetCPUDescriptorHandleForHeapStart(heap, &view);
	ID3D12Device_CreateRenderTargetView(device, texture, NULL, view);
	/* Keep the descriptor heap alive for the lifetime of the texture. */
	hr = ID3D12Resource_SetPrivateDataInterface(texture, &target_heap_key, (IUnknown *)heap);
	ID3D12DescriptorHeap_Release(heap);
	return hr;
}

DX_EXPORT HRESULT WINAPI ouro_d3d12_target(ID3D12Device *device, UINT width, UINT height, void **out)
{
	D3D12_HEAP_PROPERTIES heap = {0};
	D3D12_RESOURCE_DESC desc = {0};
	ID3D12Resource *texture = NULL;
	HRESULT hr;
	if (!out) return E_POINTER;
	*out = NULL;
	if (!device) return E_POINTER;
	if (!width || !height || width > D3D12_REQ_TEXTURE2D_U_OR_V_DIMENSION ||
	    height > D3D12_REQ_TEXTURE2D_U_OR_V_DIMENSION) return E_INVALIDARG;
	heap.Type = D3D12_HEAP_TYPE_DEFAULT;
	heap.CreationNodeMask = heap.VisibleNodeMask = 1;
	desc.Dimension = D3D12_RESOURCE_DIMENSION_TEXTURE2D;
	desc.Width = width;
	desc.Height = height;
	desc.DepthOrArraySize = desc.MipLevels = 1;
	desc.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
	desc.SampleDesc.Count = 1;
	desc.Flags = D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET;
	hr = ID3D12Device_CreateCommittedResource(device, &heap, D3D12_HEAP_FLAG_NONE, &desc,
		D3D12_RESOURCE_STATE_RENDER_TARGET, NULL, &IID_ID3D12Resource, (void **)&texture);
	if (FAILED(hr)) return hr;
	hr = create_target_view(device, texture);
	if (FAILED(hr)) ID3D12Resource_Release(texture);
	else *out = texture;
	return hr;
}

static HRESULT target_view(ID3D12GraphicsCommandList *list, ID3D12Resource *texture,
	D3D12_CPU_DESCRIPTOR_HANDLE *view)
{
	ID3D12DescriptorHeap *heap = NULL;
	UINT size = sizeof(heap);
	HRESULT hr;
	if (!list || !texture) return E_POINTER;
	hr = require_list_state(list, LIST_RECORDING);
	if (FAILED(hr)) return hr;
	hr = same_owner((ID3D12DeviceChild *)list, (ID3D12DeviceChild *)texture);
	if (FAILED(hr)) return hr;
	hr = ID3D12Resource_GetPrivateData(texture, &target_heap_key, &size, &heap);
	if (FAILED(hr)) return hr;
	if (!heap) return E_UNEXPECTED;
	if (view) heap->lpVtbl->GetCPUDescriptorHandleForHeapStart(heap, view);
	ID3D12DescriptorHeap_Release(heap);
	return S_OK;
}

DX_EXPORT HRESULT WINAPI ouro_d3d12_clear(ID3D12GraphicsCommandList *list, ID3D12Resource *texture, UINT rgba)
{
	D3D12_CPU_DESCRIPTOR_HANDLE view;
	FLOAT color[4];
	UINT i;
	HRESULT hr = target_view(list, texture, &view);
	if (FAILED(hr)) return hr;
	for (i = 0; i < 4; ++i) color[i] = (FLOAT)((rgba >> (i * 8)) & 255) / 255.0f;
	ID3D12GraphicsCommandList_ClearRenderTargetView(list, view, color, 0, NULL);
	return S_OK;
}

DX_EXPORT HRESULT WINAPI ouro_d3d12_copy_target(ID3D12GraphicsCommandList *list,
	ID3D12Resource *dst, ID3D12Resource *texture)
{
	ID3D12Device *device = NULL;
	D3D12_TEXTURE_COPY_LOCATION src = {0}, dest = {0};
	D3D12_RESOURCE_DESC desc;
	D3D12_RESOURCE_BARRIER barrier = {0};
	UINT64 required = 0;
	HRESULT hr = target_view(list, texture, NULL);
	if (FAILED(hr)) return hr;
	hr = ID3D12Resource_GetDevice(texture, &IID_ID3D12Device, (void **)&device);
	if (FAILED(hr)) return hr;
	texture->lpVtbl->GetDesc(texture, &desc);
	src.pResource = texture;
	src.Type = D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX;
	dest.pResource = dst;
	dest.Type = D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT;
	ID3D12Device_GetCopyableFootprints(device, &desc, 0, 1, 0, &dest.PlacedFootprint, NULL, NULL, &required);
	ID3D12Device_Release(device);
	hr = buffer_range(dst, D3D12_HEAP_TYPE_READBACK, 0, required);
	if (FAILED(hr)) return hr;
	hr = same_owner((ID3D12DeviceChild *)list, (ID3D12DeviceChild *)dst);
	if (FAILED(hr)) return hr;
	barrier.Type = D3D12_RESOURCE_BARRIER_TYPE_TRANSITION;
	barrier.Transition.pResource = texture;
	barrier.Transition.StateBefore = D3D12_RESOURCE_STATE_RENDER_TARGET;
	barrier.Transition.StateAfter = D3D12_RESOURCE_STATE_COPY_SOURCE;
	ID3D12GraphicsCommandList_ResourceBarrier(list, 1, &barrier);
	ID3D12GraphicsCommandList_CopyTextureRegion(list, &dest, 0, 0, 0, &src, NULL);
	barrier.Transition.StateBefore = D3D12_RESOURCE_STATE_COPY_SOURCE;
	barrier.Transition.StateAfter = D3D12_RESOURCE_STATE_RENDER_TARGET;
	ID3D12GraphicsCommandList_ResourceBarrier(list, 1, &barrier);
	return S_OK;
}

DX_EXPORT HRESULT WINAPI ouro_d3d12_close(ID3D12GraphicsCommandList *list)
{
	HRESULT hr;
	if (!list) return E_POINTER;
	hr = require_list_state(list, LIST_RECORDING);
	if (FAILED(hr)) return hr;
	hr = ID3D12GraphicsCommandList_Close(list);
	return FAILED(hr) ? hr : set_list_state(list, LIST_CLOSED);
}

DX_EXPORT HRESULT WINAPI ouro_d3d12_execute(ID3D12CommandQueue *queue, ID3D12GraphicsCommandList *list)
{
	ID3D12CommandList *lists[] = {(ID3D12CommandList *)list};
	HRESULT hr;
	if (!queue || !list) return E_POINTER;
	hr = require_list_state(list, LIST_CLOSED);
	if (FAILED(hr)) return hr;
	hr = same_owner((ID3D12DeviceChild *)queue, (ID3D12DeviceChild *)list);
	if (FAILED(hr)) return hr;
	hr = set_list_state(list, LIST_SUBMITTED);
	if (FAILED(hr)) return hr;
	ID3D12CommandQueue_ExecuteCommandLists(queue, 1, lists);
	return S_OK;
}

DX_EXPORT HRESULT WINAPI ouro_d3d12_signal(ID3D12CommandQueue *queue, ID3D12Fence *fence, UINT64 value)
{
	HRESULT hr;
	if (!queue || !fence) return E_POINTER;
	if (value == UINT64_MAX) return E_INVALIDARG;
	hr = same_owner((ID3D12DeviceChild *)queue, (ID3D12DeviceChild *)fence);
	return FAILED(hr) ? hr : ID3D12CommandQueue_Signal(queue, fence, value);
}

DX_EXPORT HRESULT WINAPI ouro_d3d12_wait(ID3D12Fence *fence, UINT64 value, DWORD timeout_ms)
{
	ULONGLONG start;
	if (!fence) return E_POINTER;
	if (value == UINT64_MAX) return E_INVALIDARG;
	start = GetTickCount64();
	for (;;) {
		UINT64 completed = ID3D12Fence_GetCompletedValue(fence);
		if (completed == UINT64_MAX) return DXGI_ERROR_DEVICE_REMOVED;
		if (completed >= value) return S_OK;
		if (timeout_ms == INFINITE) {
			HRESULT hr = ID3D12Fence_SetEventOnCompletion(fence, value, NULL);
			if (FAILED(hr)) return hr;
		} else {
			/* A timed wait must not leave an event registered with the fence. */
			if (GetTickCount64() - start >= timeout_ms) return HRESULT_FROM_WIN32(WAIT_TIMEOUT);
			Sleep(1);
		}
	}
}
#else
typedef int ouro_d3d12_requires_win64;
#endif
