# Garnet GLFW Direct3D 12 host

`require "garnet-platform-glfw-d3d12"` provides
`Garnet::Platform::D3D12GLFWHost.open`. It creates a GLFW window with no
client API (`GLFW_CLIENT_API = GLFW_NO_API`), takes its `HWND` from
`glfwGetWin32Window`, and presents through a DXGI flip-model swapchain
(`DXGI_SWAP_EFFECT_FLIP_DISCARD`) with resize handling and vsync on or off.

The host can own a [Garnet Direct3D 12
renderer](https://github.com/garnet-engine/renderer-d3d12), as
`platform-glfw-vulkan` owns a Vulkan renderer: `open(..., renderer: true)`
or `create_renderer` creates one, makes a presenter on its device and
queue, and attaches it, so `host.present(texture)` shows the renderer's
output. Applications using [d3d12.cr](https://github.com/garnet-engine/d3d12.cr)
directly instead pass their own device and direct command queue to
`create_presenter`.

## Installation

```yaml
dependencies:
  garnet-platform-glfw-d3d12:
    github: garnet-engine/platform-glfw-d3d12
    branch: main
```

Windows 10 or 11 (x64) only, with the MSVC toolchain Crystal uses (Visual
Studio 2022 Build Tools with the C++ workload and a Windows SDK) and the
prebuilt GLFW 3.4 binaries: add the `lib-vc2022` directory of
`glfw-3.4.bin.WIN64.zip` to `CRYSTAL_LIBRARY_PATH` (the glfw shard links
`glfw3dll.lib`) and to `PATH`, or copy `glfw3.dll` next to the executable.
Direct3D 12, DXGI and `d3dcompiler_47.dll` ship with Windows.

On other platforms the shard compiles, so dependents can be type-checked,
but opening a host raises `Garnet::Platform::D3D12HostError`.

## Usage

### With the Garnet renderer

```crystal
require "garnet-platform-glfw-d3d12"

Garnet::Platform::D3D12GLFWHost.open(1280, 720, "Game", renderer: true) do |host|
  renderer = host.renderer # Garnet::D3D12::Renderer
  while host.poll_events
    width, height = host.framebuffer_size
    next if width == 0 || height == 0
    output = renderer.render(draws, Garnet::Graphics::RenderTarget.new(width, height))
    host.present(output) # or host.capture(output) to read the shown frame back
  end
end
```

`create_renderer` (on the thread that will own the renderer) creates the
renderer and a presenter whose render target views are sRGB
(`R8G8B8A8UnormSrgb` over an `R8G8B8A8Unorm` swapchain), so the renderer's
linear output looks the same as on the other backends, and attaches it with
`renderer.presentation =`. `D3D12Presenter` implements
`Garnet::D3D12::Presentation`. `present(texture)` stretches the texture over
the framebuffer; `capture(texture)` presents it and returns the back buffer
as shown, as an sRGB `Garnet::Graphics::Image`. `close_renderer` detaches
and closes the presenter, then closes the renderer; leaving the `open` block
does this too.

### With your own device

```crystal
require "garnet-platform-glfw-d3d12"

Garnet::Platform::D3D12GLFWHost.open(1280, 720, "Game") do |host|
  factory = D3D12::Factory.create
  device = D3D12::Device.create(factory.default_adapter)
  queue = device.create_command_queue
  presenter = host.create_presenter(device, queue, buffer_count: 3)
  host.vsync = false # Present(0) with tearing where supported

  while host.poll_events
    next unless host.begin_frame # resizes with the window; false while minimised
    # Record: back buffer Present -> RenderTarget, draw into
    # presenter.render_target_view, RenderTarget -> Present; execute on queue.
    host.present
  end
end
```

`D3D12Presenter` owns the swapchain, its back buffers, one render target
view per buffer (optionally with a different `view_format`, such as the
sRGB variant) and a fence. `begin_frame` resizes the buffers when the
framebuffer changed (after waiting for the GPU) and waits until the current
back buffer is free; `present` presents with sync interval 1, or 0 plus
`DXGI_PRESENT_ALLOW_TEARING` when vsync is off and tearing is supported, and
signals the fence. `capture(list)` records a readback copy of the back
buffer; read it with `D3D12FrameCapture#rgba` after `wait_idle`.

The presenter may be created on a render thread (the `HWND` is captured on
the main thread when the host opens). Window calls and event polling stay
on the main thread. Closing the host closes the presenter first; the device
and queue stay with their owner.

The host also reports `framebuffer_size`, `logical_size`, `focused?`,
`iconified?` and `closed?`, and offers `wait_events`, matching the other
GLFW hosts. Feed input with `Garnet::Platform::GLFWInput` from
`garnet-platform-glfw/input`, which works with any GLFW window.

### Examples

[`examples/renderer.cr`](examples/renderer.cr) renders a lit, cascade-shadowed
3D scene with SSAO and edge lines under a spinning 2D quad with the Garnet
renderer; it takes the same environment variables as the triangle example
below (`GARNET_CAPTURE` writes the last presented frame).

[`examples/triangle.cr`](examples/triangle.cr) draws a spinning triangle with
d3d12.cr directly:

```powershell
shards install
$env:GARNET_D3D12_WARP = "1"          # optional: WARP software adapter
$env:GARNET_EXAMPLE_FRAMES = "30"     # optional: stop after 30 frames
$env:GARNET_CAPTURE = "shots\triangle.png"  # optional: write the last frame
crystal run examples/triangle.cr
```

`GARNET_VSYNC=0` presents without waiting for vertical blank.

## CI

The Windows job builds both examples, presents 30 frames of each on WARP,
reads the last back buffer back into a PNG, checks its pixels
(`.github/scripts/check_capture.py` and `check_renderer_capture.py`),
uploads the captures as an artifact and runs the host spec (hidden window,
presenting, capture, resize, vsync, and a host-owned renderer presenting its
textures through an sRGB view). The Linux job
type-checks the host and cross-compiles the examples and spec for
`x86_64-pc-windows-msvc`; lint runs Ameba.

## Contributing

1. Fork it and create a branch.
2. Keep `crystal tool format --check` and `ameba` clean.
3. Open a pull request.

## License

MIT; see [LICENSE](LICENSE).
