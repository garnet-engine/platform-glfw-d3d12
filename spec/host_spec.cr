require "spec"
require "../src/garnet-platform-glfw-d3d12"

{% if flag?(:win32) %}
  # Clears the current back buffer, optionally capturing it, and presents.
  def clear_frame(host, device, queue, allocator, list, color, &) : Garnet::Platform::D3D12FrameCapture?
    presenter = host.presenter
    host.begin_frame.should be_true
    allocator.reset
    list.reset(allocator)
    buffer = presenter.back_buffer
    list.transition(buffer, D3D12::ResourceStates::Present, D3D12::ResourceStates::RenderTarget)
    list.clear_render_target_view(presenter.render_target_view, color)
    capture = yield list
    list.transition(buffer, D3D12::ResourceStates::RenderTarget, D3D12::ResourceStates::Present)
    list.close
    queue.execute(list)
    host.present
    presenter.wait_idle
    capture
  end

  describe Garnet::Platform::D3D12GLFWHost do
    it "presents through a flip-model swapchain on a device the caller provides" do
      factory = D3D12::Factory.create
      adapter = factory.default_adapter
      device = D3D12::Device.create(adapter)
      queue = device.create_command_queue
      allocator = device.create_command_allocator
      list = device.create_command_list(allocator)
      list.close
      begin
        Garnet::Platform::D3D12GLFWHost.open(160, 120, "d3d12 host spec", visible: false) do |host|
          host.hwnd.null?.should be_false
          expect_raises(Garnet::Platform::D3D12HostError, /no presenter/) { host.presenter }
          host.vsync = false
          presenter = host.create_presenter(device, queue, buffer_count: 2)
          presenter.vsync?.should be_false
          presenter.buffer_count.should eq(2)
          presenter.swap_chain.desc.swap_effect.should eq(D3D12::SwapEffect::FlipDiscard)
          expect_raises(Garnet::Platform::D3D12HostError, /already has a presenter/) { host.create_presenter(device, queue) }

          width, height = host.framebuffer_size
          {presenter.width, presenter.height}.should eq({width, height})
          indices = Set(Int32).new
          3.times do
            indices << presenter.back_buffer_index
            clear_frame(host, device, queue, allocator, list, {0.0_f32, 0.0_f32, 1.0_f32, 1.0_f32}) { nil }
          end
          indices.size.should eq(2)

          capture = clear_frame(host, device, queue, allocator, list, {1.0_f32, 0.0_f32, 0.0_f32, 1.0_f32}) { |recording| presenter.capture(recording) }
          capture = capture.should_not be_nil
          pixels = capture.rgba
          pixels.size.should eq(width * height * 4)
          pixels[0, 4].should eq(Bytes[255, 0, 0, 255])
          pixels[pixels.size - 4, 4].should eq(Bytes[255, 0, 0, 255])
          capture.release

          host.vsync = true
          presenter.vsync?.should be_true
          host.window.size = {200, 150}
          ::GLFW.poll_events
          new_width, new_height = host.framebuffer_size
          clear_frame(host, device, queue, allocator, list, {0.0_f32, 1.0_f32, 0.0_f32, 1.0_f32}) { nil }
          {presenter.width, presenter.height}.should eq({new_width, new_height})
          presenter.swap_chain.desc.width.should eq(new_width)
          presenter.resize(0, 0).should be_false

          host.close_presenter
          presenter.closed?.should be_true
          host.presenter?.should be_nil
          expect_raises(Garnet::Platform::D3D12HostError, /closed/) { presenter.present }
        end
      ensure
        [list, allocator, queue, device, adapter, factory].each(&.release)
      end
    end
  end
{% end %}
