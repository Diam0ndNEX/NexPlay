# NexPlay 9.8.0: writes a tiny RPG Maker XP or VX Ace game (no RTP needed) for the Simulator test games.
# usage: ruby make_rgss_game.rb <folder> xp|vxace "<title>"
require 'zlib'
require 'fileutils'

dir, kind, title = ARGV
FileUtils.mkdir_p(File.join(dir, 'Data'))
code = <<~RUBY
  puts "bench: ruby start"
  w = Graphics.width
  h = Graphics.height
  b = Bitmap.new(w, h)
  b.fill_rect(0, 0, w, h, Color.new(40, 120, 220))
  b.fill_rect(w / 4, h / 4, w / 2, h / 2, Color.new(250, 200, 40))
  s = Sprite.new
  s.bitmap = b
  puts "bench: ready \#{w}x\#{h}"
  frames = 0
  loop do
    Graphics.update
    Input.update
    frames += 1
    puts "bench: frame \#{frames}" if frames % 300 == 0
  end
RUBY
scripts = [[1, 'Main', Zlib::Deflate.deflate(code)]]
if kind == 'xp'
  File.binwrite(File.join(dir, 'Data', 'Scripts.rxdata'), Marshal.dump(scripts))
  ini = "[Game]\r\nLibrary=RGSS104E.dll\r\nScripts=Data\\Scripts.rxdata\r\nTitle=#{title}\r\nRTP1=\r\n"
else
  File.binwrite(File.join(dir, 'Data', 'Scripts.rvdata2'), Marshal.dump(scripts))
  ini = "[Game]\r\nRTP=\r\nLibrary=System\\RGSS301.dll\r\nScripts=Data\\Scripts.rvdata2\r\nTitle=#{title}\r\nDescription=\r\n"
end
File.binwrite(File.join(dir, 'Game.ini'), ini)
puts "wrote #{dir}"
