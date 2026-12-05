# Stub RGSS (VX Ace and XP shapes) to exercise states.rb.
mode = ARGV[0]
module Graphics; def self.update; end; end
class Scene_Map; end
class Scene_Title; end
class Interp; def running?; false; end; end
class GSys
  attr_accessor :save_count, :map_interpreter, :playing_bgm, :playing_bgs
  def initialize; @save_count = 3; @map_interpreter = Interp.new; end
  def on_before_save; @save_count += 1; end
  def on_after_load; $loaded_hook = true; end
  def bgm_play(x); end
  def bgs_play(x); end
end
class GMap; attr_accessor :map_id, :hp; def initialize; @map_id = 7; end; def interpreter; Interp.new; end; def display_name; 'Forest'; end; def update; end; end
class GMsg; def busy?; false; end; def visible; false; end; end
class GTemp; def message_window_showing; false; end; end
if mode == 'ace'
  module SceneManager; class << self; attr_accessor :scene; end; def self.goto(k); @scene = k.new; end; end
  module DataManager
    def self.make_save_header; { :h => 1 }; end
    def self.make_save_contents; { :system => $game_system, :map => $game_map, :hp => $hp }; end
    def self.extract_save_contents(c); $game_system = c[:system]; $game_map = c[:map]; $hp = c[:hp]; end
    def self.reload_map_if_updated; end
  end
  SceneManager.scene = Scene_Map.new
else
  class Scene_File; def initialize(h); end; end
  class Scene_Save < Scene_File
    def initialize; super('x'); end
    def write_save_data(f); $game_system.save_count += 1; Marshal.dump([$game_system, $game_map, $hp], f); end
  end
  class Scene_Load < Scene_File
    def initialize; super('y'); end
    def read_save_data(f); $game_system, $game_map, $hp = Marshal.load(f); end
  end
  $scene = Scene_Map.new
end
$game_system = GSys.new; $game_map = GMap.new; $game_message = GMsg.new; $game_temp = GTemp.new; $hp = 10
src = File.read(File.join(File.dirname(__FILE__), 'states.rb')).gsub('NEXPLAY_STATES_DIR', '/tmp/st/dir')
Dir.mkdir('/tmp/st/dir') unless File.exist?('/tmp/st/dir')
eval(src)
def cmd(c); File.open('/tmp/st/dir/cmd.txt', 'wb') { |f| f.write(c) }; 10.times { Graphics.update }; r = File.read('/tmp/st/dir/result.txt'); File.delete('/tmp/st/dir/result.txt'); r; end
puts NexStates.kind.inspect
puts cmd('save /tmp/st/dir/s.bin')
puts 'save_count kept: ' + $game_system.save_count.to_s
$hp = 99
puts cmd('load /tmp/st/dir/s.bin')
puts 'hp after load: ' + $hp.to_s + (mode == 'ace' ? ' hook=' + $loaded_hook.inspect + ' scene=' + SceneManager.scene.class.to_s : ' scene=' + $scene.class.to_s)
$scene = Scene_Title.new if mode != 'ace'
SceneManager.scene = Scene_Title.new if mode == 'ace'
puts cmd('save /tmp/st/dir/s2.bin')
