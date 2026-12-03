module Garnet::Platform
  # Raised for host and presenter misuse, such as using a closed host.
  class D3D12HostError < Exception
  end

  # Back-buffer pixels copied to a readback buffer by `D3D12Presenter#capture`.
  #
  # The copy completes with the frame's command list; read it with `#rgba`
  # after the GPU has finished (for example after `D3D12Presenter#wait_idle`).
  class D3D12FrameCapture
    getter width : Int32
    getter height : Int32
    getter format : ::D3D12::Format
    @buffer : ::D3D12::Resource
    @row_pitch : Int32

    protected def initialize(@buffer, @width, @height, @format, @row_pitch)
    end

    # Tightly packed RGBA8 rows, top row first. BGRA back buffers are
    # swizzled to RGBA.
    def rgba : Bytes
      raw = @buffer.read(@row_pitch * (@height - 1) + @width * 4)
      bgra = @format.in?(::D3D12::Format::B8G8R8A8Unorm, ::D3D12::Format::B8G8R8A8UnormSrgb)
      pixels = Bytes.new(@width * @height * 4)
      @height.times do |y|
        row = raw[y * @row_pitch, @width * 4]
        target = pixels[y * @width * 4, @width * 4]
        target.copy_from(row)
        next unless bgra
        @width.times { |x| target.swap(x * 4, x * 4 + 2) }
      end
      pixels
    end

    def release : Nil
      @buffer.release
    end
  end

  # A DXGI flip-model swapchain for one window, presenting through a
  # Direct3D 12 queue the caller (normally the renderer) owns.
  #
  # The presenter owns the swapchain, its back buffers, one render target
  # view per buffer and a fence that tracks when each buffer is free again.
  # It borrows *device* and *queue*: `#close` waits for the GPU and releases
  # only what the presenter created.
  #
  # Per frame: `#begin_frame` (resizes when needed and waits until the
  # current back buffer is free), record commands that transition
  # `#back_buffer` from `Present` to `RenderTarget` and back while drawing
  # into `#render_target_view`, execute them on the queue, then `#present`.
  class D3D12Presenter
    include Garnet::D3D12::Presentation

    getter device : ::D3D12::Device
    getter queue : ::D3D12::CommandQueue
    getter swap_chain : ::D3D12::SwapChain
    getter buffer_count : Int32
    # Swapchain buffer format (`R8G8B8A8Unorm`, `B8G8R8A8Unorm`,
    # `R10G10B10A2Unorm` or `R16G16B16A16Float`).
    getter format : ::D3D12::Format
    # Format of the render target views, such as the sRGB variant of `#format`.
    getter view_format : ::D3D12::Format
    getter width : Int32
    getter height : Int32
    # Whether presentation waits for vertical blank. Without it, frames are
    # presented immediately, with tearing when the system supports it.
    property? vsync : Bool = true
    getter? tearing_supported : Bool
    getter? closed = false

    @buffers = [] of ::D3D12::Resource
    @rtv_heap : ::D3D12::DescriptorHeap
    @fence : ::D3D12::Fence
    @fence_values : Array(UInt64)
    @fence_value = 0_u64
    @swap_chain_flags : UInt32

    def initialize(@device, @queue, hwnd : Void*, width : Int, height : Int, *, buffer_count : Int = 3,
                   @format = ::D3D12::Format::R8G8B8A8Unorm, view_format : ::D3D12::Format? = nil)
      raise ArgumentError.new("flip-model swapchains need 2 to 16 buffers") unless 2 <= buffer_count <= 16
      @buffer_count = buffer_count.to_i32
      @view_format = view_format || @format
      @width = ::Math.max(width.to_i32, 1)
      @height = ::Math.max(height.to_i32, 1)
      factory = ::D3D12::Factory.create
      begin
        @tearing_supported = factory.tearing_supported?
        @swap_chain_flags = @tearing_supported ? ::D3D12::SwapChainFlags::AllowTearing.value.to_u32 : 0_u32
        desc = LibD3D12::SwapChainDesc1.new(width: @width, height: @height, format: @format, stereo: 0,
          sample_desc: LibD3D12::SampleDesc.new(count: 1, quality: 0), buffer_usage: LibD3D12::DXGI_USAGE_RENDER_TARGET_OUTPUT,
          buffer_count: @buffer_count, scaling: ::D3D12::Scaling::Stretch, swap_effect: ::D3D12::SwapEffect::FlipDiscard,
          alpha_mode: ::D3D12::AlphaMode::Unspecified, flags: @swap_chain_flags)
        @swap_chain = factory.create_swap_chain(@queue, hwnd, desc)
        factory.make_window_association(hwnd)
      ensure
        factory.release
      end
      @rtv_heap = @device.create_descriptor_heap(::D3D12::DescriptorHeapType::Rtv, @buffer_count)
      @fence = @device.create_fence
      @fence_values = Array(UInt64).new(@buffer_count, 0_u64)
      acquire_buffers
    end

    # Index of the back buffer the next frame renders into.
    def back_buffer_index : Int32
      check
      @swap_chain.current_back_buffer_index
    end

    def back_buffer : ::D3D12::Resource
      @buffers[back_buffer_index]
    end

    def render_target_view : ::D3D12::CPUDescriptorHandle
      @rtv_heap.cpu_handle(back_buffer_index)
    end

    # Resizes the back buffers to *width* × *height* when they differ,
    # waiting for the GPU first. Returns `true` when it resized. Sizes of 0
    # (a minimised window) are ignored.
    def resize(width : Int, height : Int) : Bool
      check
      return false if width <= 0 || height <= 0
      return false if width == @width && height == @height
      wait_idle
      @buffers.each(&.release)
      @buffers.clear
      @swap_chain.resize_buffers(width, height, @buffer_count, @format, @swap_chain_flags)
      @width = width.to_i32
      @height = height.to_i32
      acquire_buffers
      true
    end

    # Prepares a frame of *width* × *height* pixels: resizes if needed and
    # waits until the current back buffer is no longer in use. Returns
    # `false` when there is nothing to draw (a minimised window).
    def begin_frame(width : Int = @width, height : Int = @height) : Bool
      check
      return false if width <= 0 || height <= 0
      resize(width, height)
      @fence.wait(@fence_values[back_buffer_index])
      true
    end

    # Presents the back buffer. Commands drawing it must already be
    # submitted to `#queue`. Returns `false` when the window is occluded.
    def present : Bool
      check
      index = back_buffer_index
      sync_interval = vsync? ? 1_u32 : 0_u32
      flags = !vsync? && tearing_supported? ? LibD3D12::DXGI_PRESENT_ALLOW_TEARING : 0_u32
      shown = @swap_chain.present(sync_interval, flags)
      @fence_value += 1
      @queue.signal(@fence, @fence_value)
      @fence_values[index] = @fence_value
      shown
    end

    # Records a copy of the current back buffer into a readback buffer on
    # *list*. The back buffer must be in the `RenderTarget` state; it is
    # left in that state.
    def capture(list : ::D3D12::GraphicsCommandList) : D3D12FrameCapture
      buffer = back_buffer
      footprints = @device.copyable_footprints(buffer.desc)
      readback = @device.create_buffer(footprints.total_bytes, ::D3D12::HeapType::Readback)
      list.transition(buffer, ::D3D12::ResourceStates::RenderTarget, ::D3D12::ResourceStates::CopySource)
      list.copy_texture_region(::D3D12.footprint_location(readback, footprints.layouts[0]), ::D3D12.subresource_location(buffer))
      list.transition(buffer, ::D3D12::ResourceStates::CopySource, ::D3D12::ResourceStates::RenderTarget)
      D3D12FrameCapture.new(readback, @width, @height, @format, footprints.layouts[0].footprint.row_pitch.to_i32)
    end

    # Blocks until the queue has finished all submitted work.
    def wait_idle : Nil
      check
      @fence_value += 1
      @queue.signal(@fence, @fence_value)
      @fence.wait(@fence_value)
    end

    # Waits for the GPU and releases the swapchain and its buffers. The
    # device and queue stay with their owner. Repeated calls have no effect.
    def close : Nil
      return if @closed
      wait_idle
      @closed = true
      @buffers.each(&.release)
      @buffers.clear
      @rtv_heap.release
      @swap_chain.release
      @fence.release
    end

    private def acquire_buffers : Nil
      view = LibD3D12::RenderTargetViewUnion.new
      view.texture_2d = LibD3D12::Tex2DRTV.new(mip_slice: 0, plane_slice: 0)
      desc = LibD3D12::RenderTargetViewDesc.new(format: @view_format, view_dimension: ::D3D12::RTVDimension::Texture2D, view: view)
      @buffer_count.times do |index|
        buffer = @swap_chain.buffer(index)
        @buffers << buffer
        @device.create_render_target_view(buffer, @rtv_heap.cpu_handle(index), desc)
      end
      @fence_values.fill(@fence.completed_value)
    end

    private def check
      raise D3D12HostError.new("Direct3D 12 presenter is closed") if @closed
    end
  end
end
