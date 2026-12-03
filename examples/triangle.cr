# Opens a window and draws a spinning triangle with d3d12.cr directly,
# presenting through the host's DXGI flip-model swapchain.
#
#   GARNET_D3D12_WARP=1     use the WARP software adapter
#   GARNET_EXAMPLE_FRAMES=N stop after N frames
#   GARNET_CAPTURE=out.png  write the last frame, read back from the GPU
#   GARNET_VSYNC=0          present without waiting for vertical blank
require "../src/garnet-platform-glfw-d3d12"
require "./png_writer"

SHADER = <<-HLSL
  cbuffer Frame : register(b0) { float angle; float aspect; };

  struct VertexOut {
    float4 position : SV_Position;
    float4 color : COLOR;
  };

  VertexOut vs_main(float2 position : POSITION, float4 color : COLOR) {
    float s = sin(angle), c = cos(angle);
    float2 p = float2(position.x * c - position.y * s, position.x * s + position.y * c);
    VertexOut result;
    result.position = float4(p.x / aspect, p.y, 0.0, 1.0);
    result.color = color;
    return result;
  }

  float4 ps_main(VertexOut input) : SV_Target {
    return input.color;
  }
  HLSL

CLEAR = {0.08_f32, 0.09_f32, 0.14_f32, 1.0_f32}

limit = ENV["GARNET_EXAMPLE_FRAMES"]?.try(&.to_i)
capture_path = ENV["GARNET_CAPTURE"]?
frames = 0

Garnet::Platform::D3D12GLFWHost.open(640, 480, "Garnet • Direct3D 12 triangle") do |host|
  factory = D3D12::Factory.create
  adapter = factory.default_adapter
  device = D3D12::Device.create(adapter)
  queue = device.create_command_queue
  puts "Direct3D 12 adapter: #{adapter.desc.name}"

  host.vsync = ENV["GARNET_VSYNC"]? != "0"
  presenter = host.create_presenter(device, queue)

  vs = D3D12::Compiler.compile_bytes(SHADER, "vs_main", "vs_5_1", name: "triangle.hlsl")
  ps = D3D12::Compiler.compile_bytes(SHADER, "ps_main", "ps_5_1", name: "triangle.hlsl")
  root = device.create_root_signature(D3D12::RootSignatureDesc.new([D3D12::RootParameter.constants(2, 0, visibility: D3D12::ShaderVisibility::Vertex)]))
  desc = D3D12::GraphicsPipelineDesc.new(root, vs, ps)
  desc.input_layout = [
    D3D12::InputElement.new("POSITION", D3D12::Format::R32G32Float, 0_u32),
    D3D12::InputElement.new("COLOR", D3D12::Format::R32G32B32A32Float, 8_u32),
  ]
  desc.render_target_formats = [presenter.view_format]
  pipeline = device.create_graphics_pipeline_state(desc)

  vertices = Slice[
    0.0_f32, 0.8_f32, 1.0_f32, 0.25_f32, 0.2_f32, 1.0_f32,
    0.69_f32, -0.4_f32, 0.2_f32, 0.85_f32, 0.35_f32, 1.0_f32,
    -0.69_f32, -0.4_f32, 0.25_f32, 0.4_f32, 1.0_f32, 1.0_f32,
  ]
  vertex_buffer = device.create_buffer(vertices.bytesize, D3D12::HeapType::Upload)
  vertex_buffer.write(vertices.to_unsafe_bytes)
  view = D3D12::VertexBufferView.new(buffer_location: vertex_buffer.gpu_virtual_address, size_in_bytes: vertices.bytesize, stride_in_bytes: 24)

  allocators = Array.new(presenter.buffer_count) { device.create_command_allocator }
  list = device.create_command_list(allocators[0])
  list.close
  capture = nil

  while host.poll_events
    unless host.begin_frame
      host.wait_events(50.milliseconds)
      next
    end
    allocator = allocators[presenter.back_buffer_index]
    allocator.reset
    list.reset(allocator, pipeline)
    back_buffer = presenter.back_buffer
    list.transition(back_buffer, D3D12::ResourceStates::Present, D3D12::ResourceStates::RenderTarget)
    list.clear_render_target_view(presenter.render_target_view, CLEAR)
    list.set_render_targets([presenter.render_target_view])
    list.set_viewport(0, 0, presenter.width, presenter.height)
    list.set_scissor_rect(0, 0, presenter.width, presenter.height)
    list.set_graphics_root_signature(root)
    list.set_graphics_root_constants(0, Slice[frames * 0.02_f32, presenter.width / presenter.height.to_f32])
    list.set_primitive_topology(D3D12::PrimitiveTopology::Trianglelist)
    list.set_vertex_buffers(0, [view])
    list.draw_instanced(3)
    last = limit && frames + 1 >= limit
    capture = presenter.capture(list) if last && capture_path
    list.transition(back_buffer, D3D12::ResourceStates::RenderTarget, D3D12::ResourceStates::Present)
    list.close
    queue.execute(list)
    host.present
    frames += 1
    break if last
  end

  presenter.wait_idle
  if (frame = capture) && (path = capture_path)
    Dir.mkdir_p(File.dirname(path))
    PNGWriter.write(path, frame.width, frame.height, frame.rgba)
    frame.release
    puts "Captured #{frame.width}x#{frame.height} frame to #{path}"
  end

  host.close_presenter
  [list, vertex_buffer, pipeline, root, queue, device, adapter, factory].each(&.release)
  allocators.each(&.release)
end
puts "Presented #{frames} Direct3D 12 frames"
