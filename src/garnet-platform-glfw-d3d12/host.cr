module Garnet::Platform
  # Owns a GLFW window (with no client API) for a Direct3D 12 session and
  # the DXGI presenter that shows frames in it.
  #
  # The host does not create a device. Whoever renders (the Direct3D 12
  # renderer, or an application using d3d12.cr directly) passes its device
  # and direct queue to `#create_presenter`, mirroring how the Vulkan host
  # hands its window surface to the Vulkan renderer.
  class D3D12GLFWHost
    getter window : ::GLFW::Window
    # The window's Win32 handle, captured on the main thread so presenters
    # can be created on a render thread.
    getter hwnd : Void*
    @presenter : D3D12Presenter? = nil
    @closed = false
    @vsync = true

    # Yields a host for a new window; the presenter (if any) and the window
    # are closed when the block exits. GLFW runs on the calling thread,
    # which must be the main thread.
    def self.open(width : Int32, height : Int32, title : String, visible = true, &)
      ::GLFW.run do
        ::GLFW.default_window_hints
        ::GLFW.window_hint(::GLFW::WindowHint::ClientAPI, ::GLFW::ClientAPI::None)
        ::GLFW.window_hint(::GLFW::WindowHint::Visible, visible)
        window = ::GLFW::Window.new(width, height, title)
        begin
          host = new(window)
          begin
            yield host
          ensure
            host.close_presenter
            host.mark_closed
          end
        ensure
          window.close
        end
      end
    end

    private def initialize(@window)
      @hwnd = D3D12GLFWHost.native_handle(@window)
    end

    # The Win32 `HWND` of *window*.
    def self.native_handle(window : ::GLFW::Window) : Void*
      {% if flag?(:win32) %}
        window.win32_window
      {% else %}
        raise D3D12HostError.new("Direct3D 12 windows require Windows")
      {% end %}
    end

    # Creates the window's presenter on the calling thread, which then owns
    # it, presenting through *queue* (a direct queue of *device*). Raises if
    # one exists.
    def create_presenter(device : ::D3D12::Device, queue : ::D3D12::CommandQueue, *, buffer_count : Int = 3,
                         format : ::D3D12::Format = ::D3D12::Format::R8G8B8A8Unorm,
                         view_format : ::D3D12::Format? = nil) : D3D12Presenter
      check_open
      raise D3D12HostError.new("Direct3D 12 GLFW host already has a presenter") if @presenter
      width, height = window.framebuffer_size
      created = D3D12Presenter.new(device, queue, @hwnd, width, height, buffer_count: buffer_count, format: format, view_format: view_format)
      created.vsync = @vsync
      @presenter = created
    end

    # The presenter. Raises before `#create_presenter`.
    def presenter : D3D12Presenter
      @presenter || raise D3D12HostError.new("Direct3D 12 GLFW host has no presenter yet; call create_presenter")
    end

    def presenter? : D3D12Presenter?
      @presenter
    end

    # Closes the presenter on its owner thread. Repeated calls have no effect.
    def close_presenter : Nil
      if presenter = @presenter
        @presenter = nil
        presenter.close
      end
    end

    # Whether presentation waits for vertical blank; applies to the current
    # presenter and to one created later.
    def vsync? : Bool
      @vsync
    end

    # :ditto:
    def vsync=(value : Bool) : Bool
      @vsync = value
      @presenter.try &.vsync = value
      value
    end

    # Resizes the presenter to the framebuffer and waits for a free back
    # buffer. Returns `false` while the window is minimised.
    def begin_frame : Bool
      check
      width, height = window.framebuffer_size
      presenter.begin_frame(width, height)
    end

    # Presents the current back buffer.
    def present : Bool
      check
      presenter.present
    end

    protected def mark_closed
      @closed = true
    end

    # Framebuffer size in pixels.
    def framebuffer_size : Tuple(Int32, Int32)
      check
      window.framebuffer_size
    end

    # Window size in screen points (logical units).
    def logical_size : Tuple(Int32, Int32)
      check
      window.size
    end

    def focused? : Bool
      check
      window.attribute(::GLFW::WindowHint::Focused) != 0
    end

    def iconified? : Bool
      check
      window.attribute(::GLFW::WindowHint::Iconified) != 0
    end

    # Reports whether the host closed or the window was asked to close.
    def closed? : Bool
      @closed || window.closed? || window.should_close?
    end

    # Blocks for up to *timeout* waiting for events.
    def wait_events(timeout : Time::Span) : Nil
      check
      ::GLFW.wait_events(timeout.total_seconds)
    end

    # Processes pending events and returns `true` while the window stays open.
    def poll_events : Bool
      check
      ::GLFW.poll_events
      !window.should_close?
    end

    private def check_open
      raise D3D12HostError.new("Direct3D 12 GLFW host is closed") if @closed
    end

    private def check
      check_open
      window.session.check
    end
  end
end
