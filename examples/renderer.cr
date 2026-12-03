# Opens a window with a Garnet Direct3D 12 renderer: a lit, shadowed 3D
# scene with SSAO and edge lines, composited under a spinning textured 2D
# quad, presented through the host's DXGI flip-model swapchain.
#
#   GARNET_D3D12_WARP=1     use the WARP software adapter
#   GARNET_EXAMPLE_FRAMES=N stop after N frames
#   GARNET_CAPTURE=out.png  write the last presented frame, read back from the GPU
#   GARNET_VSYNC=0          present without waiting for vertical blank
require "../src/garnet-platform-glfw-d3d12"
require "./png_writer"

alias G = Garnet::Graphics
alias M = Garnet::Math::Mat4
alias V = Garnet::Math::Vec3

# A UV sphere with normals.
def sphere(radius : Float32, rings = 24, segments = 32) : G::Mesh3D
  points, normals, uvs, indices = [] of Float32, [] of Float32, [] of Float32, [] of UInt32
  (rings + 1).times do |ring|
    polar = Math::PI * ring / rings
    (segments + 1).times do |segment|
      azimuth = 2 * Math::PI * segment / segments
      n = {Math.sin(polar) * Math.cos(azimuth), Math.cos(polar), Math.sin(polar) * Math.sin(azimuth)}
      normals.concat(n.map(&.to_f32))
      points.concat(n.map { |value| (value * radius).to_f32 })
      uvs.concat([segment / segments.to_f32, ring / rings.to_f32])
    end
  end
  rings.times do |ring|
    segments.times do |segment|
      a = (ring * (segments + 1) + segment).to_u32
      b = a + segments + 1
      indices.concat([a, a + 1, b, b, a + 1, b + 1])
    end
  end
  G::Mesh3D.new(G::Stream(Float32).new(points), G::Stream(UInt32).new(indices),
    uvs: G::Stream(Float32).new(uvs), normals: G::Stream(Float32).new(normals))
end

checker = G::Texture.new(G::Image.new(8, 8, Bytes.new(8 * 8 * 4) do |i|
  pixel = i // 4
  on = (pixel % 8 // 2 + pixel // 8 // 2).even?
  channel = i % 4
  channel == 3 ? 255_u8 : on ? {240_u8, 200_u8, 90_u8}[channel] : {40_u8, 90_u8, 160_u8}[channel]
end))
floor = G::Mesh3D.new(G::Stream(Float32).new([-4_f32, 0_f32, -4_f32, 4_f32, 0_f32, -4_f32, 4_f32, 0_f32, 4_f32, -4_f32, 0_f32, 4_f32]),
  G::Stream(UInt32).new([0_u32, 2_u32, 1_u32, 0_u32, 3_u32, 2_u32]),
  normals: G::Stream(Float32).new([0_f32, 1_f32, 0_f32] * 4))
ball = sphere(0.8_f32)
quad = G::Mesh.new(
  G::Stream(Float32).new([-1_f32, 1_f32, -1_f32, -1_f32, 1_f32, 1_f32, 1_f32, -1_f32]),
  G::Stream(Float32).new([0_f32, 0_f32, 0_f32, 1_f32, 1_f32, 0_f32, 1_f32, 1_f32]),
  G::Stream(UInt32).new([0_u32, 1_u32, 2_u32, 2_u32, 1_u32, 3_u32]))
sun = V.new(0.6_f32, 1_f32, 0.4_f32)
environment = G::Environment3D.new(Garnet::Color.new(0.3_f32, 0.32_f32, 0.38_f32, 1_f32),
  [G::Light3D.directional(sun, Garnet::Color.new(1_f32, 0.96_f32, 0.88_f32, 1_f32), 1.3_f32)])

limit = ENV["GARNET_EXAMPLE_FRAMES"]?.try(&.to_i)
capture_path = ENV["GARNET_CAPTURE"]?
frames = 0

Garnet::Platform::D3D12GLFWHost.open(640, 480, "Garnet • Direct3D 12 renderer", renderer: true) do |host|
  renderer = host.renderer
  puts "Direct3D 12 adapter: #{renderer.device_name}#{renderer.warp? ? " (WARP)" : ""}"
  host.vsync = ENV["GARNET_VSYNC"]? != "0"
  while host.poll_events
    width, height = host.framebuffer_size
    if width > 0 && height > 0
      angle = frames * 0.03_f32
      eye = V.new(3.2_f32 * Math.sin(angle * 0.3).to_f32, 2.2_f32, 3.2_f32 * Math.cos(angle * 0.3).to_f32)
      camera = M.perspective(0.9_f32, width / height.to_f32, 0.1_f32, 30_f32) * M.look_at(eye, V.new(0_f32, 0.4_f32, 0_f32))
      draws = [
        G::Draw3D.new(floor, material: G::Material3D.new(tint: Garnet::Color.new(0.42_f32, 0.4_f32, 0.38_f32, 1_f32), physical: G::PhysicalMaterial3D.new(roughness: 0.9_f32))),
        G::Draw3D.new(ball, M.identity.translate(0_f32, 0.8_f32 + 0.2_f32 * Math.sin(angle).to_f32, 0_f32),
          material: G::Material3D.new(texture: checker, sampler: G::Sampler3D.new(G::Filter::Nearest), physical: G::PhysicalMaterial3D.new(roughness: 0.4_f32))),
      ]
      shadow = G::Shadow3D.cascaded(sun, camera, 512, draws, near: 0.1_f32, far: 30_f32)
      frame = G::Frame3D.new(draws, camera, G::RenderTarget.new(width, height), Garnet::Color.new(0.08_f32, 0.09_f32, 0.14_f32, 1_f32),
        environment: environment, eye: eye, shadow: shadow, ssao: G::SSAO3D.new, edges: G::Edges3D.new)
      scene = renderer.render(frame)
      spin = M.identity.translate(0.65_f32, 0.6_f32).scale(0.2_f32 * height / width, 0.2_f32).rotate_z(angle)
      output = renderer.render([
        G::Draw.new(quad, G::Material.new(G::TextureRegion.new(scene))),
        G::Draw.new(quad, G::Material.new(G::TextureRegion.new(checker), tint: Garnet::Color.new(1_f32, 1_f32, 1_f32, 0.85_f32)), spin),
      ], G::RenderTarget.new(width, height))
      frames += 1
      if capture_path && limit && frames >= limit
        if image = host.capture(output)
          Dir.mkdir_p(File.dirname(capture_path))
          PNGWriter.write(capture_path, image.width, image.height, image.bytes)
          puts "Wrote #{capture_path} (#{image.width}x#{image.height})"
        end
      else
        host.present(output)
      end
      renderer.collect
    end
    break if limit && frames >= limit
  end
end
puts "Presented #{frames} Direct3D 12 frames"
