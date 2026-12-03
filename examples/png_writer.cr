require "digest/crc32"

# Minimal RGBA8 PNG encoder using stored (uncompressed) deflate blocks, so
# the example needs no zlib.
module PNGWriter
  def self.write(path : String, width : Int32, height : Int32, rgba : Bytes) : Nil
    raise ArgumentError.new("expected #{width * height * 4} bytes") unless rgba.size == width * height * 4
    raw = IO::Memory.new
    height.times do |y|
      raw.write_byte(0_u8) # filter: none
      raw.write(rgba[y * width * 4, width * 4])
    end
    File.open(path, "wb") do |io|
      io.write(Bytes[0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a])
      header = IO::Memory.new
      header.write_bytes(width.to_u32, IO::ByteFormat::BigEndian)
      header.write_bytes(height.to_u32, IO::ByteFormat::BigEndian)
      header.write(Bytes[8, 6, 0, 0, 0]) # 8-bit RGBA, deflate, no filter, no interlace
      chunk(io, "IHDR", header.to_slice)
      chunk(io, "IDAT", zlib_stored(raw.to_slice))
      chunk(io, "IEND", Bytes.empty)
    end
  end

  private def self.chunk(io : IO, type : String, data : Bytes) : Nil
    io.write_bytes(data.size.to_u32, IO::ByteFormat::BigEndian)
    io.write(type.to_slice)
    io.write(data)
    crc = Digest::CRC32.update(data, Digest::CRC32.checksum(type.to_slice))
    io.write_bytes(crc, IO::ByteFormat::BigEndian)
  end

  private def self.zlib_stored(data : Bytes) : Bytes
    out = IO::Memory.new
    out.write(Bytes[0x78, 0x01])
    offset = 0
    loop do
      size = Math.min(data.size - offset, 0xffff)
      last = offset + size >= data.size
      out.write_byte(last ? 1_u8 : 0_u8)
      out.write_bytes(size.to_u16, IO::ByteFormat::LittleEndian)
      out.write_bytes((~size).to_u16!, IO::ByteFormat::LittleEndian)
      out.write(data[offset, size])
      offset += size
      break if last
    end
    out.write_bytes(adler32(data), IO::ByteFormat::BigEndian)
    out.to_slice
  end

  private def self.adler32(data : Bytes) : UInt32
    a = 1_u32
    b = 0_u32
    data.each do |byte|
      a = (a + byte) % 65521
      b = (b + a) % 65521
    end
    (b << 16) | a
  end
end
