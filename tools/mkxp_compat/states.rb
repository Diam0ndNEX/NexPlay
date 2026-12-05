# NexPlay save states for RPG Maker XP / VX / VX Ace (9.9.0). Preloaded after mkxp-compat.rb; NexPlay replaces
# NEXPLAY_STATES_DIR with its folder for this game. Ruby 1.8 compatible (XP's core): no block-parameter defaults,
# no keyword arguments, no File.write, no safe navigation.
#
# NexPlay writes "save <path>" or "load <path>" into cmd.txt; this checks for it every 10 frames from
# Graphics.update, does it with the game's own save code (the same data its save files hold) and answers in
# result.txt: "ok <where>" or "error <text>".
module NexStates
  DIR = 'NEXPLAY_STATES_DIR'
  CMD = DIR + '/cmd.txt'
  OUT = DIR + '/result.txt'
  @tick = 0

  def self.answer(text)
    part = OUT + '.part'
    File.open(part, 'wb') { |f| f.write(text) }
    File.rename(part, OUT)
  rescue Exception
    nil
  end

  def self.tick
    @tick += 1
    return if @tick % 10 != 0
    return unless File.exist?(CMD)
    line = File.open(CMD, 'rb') { |f| f.read }.to_s.strip
    begin
      File.delete(CMD)
    rescue Exception
      nil
    end
    verb, path = line.split(' ', 2)
    if verb == 'save'
      answer(save(path))
    elsif verb == 'load'
      answer(load(path))
    else
      answer('error unknown command')
    end
  rescue Exception => e
    answer('error ' + e.class.to_s + ': ' + e.message.to_s)
  end

  def self.has_method(klass, name)
    klass.method_defined?(name) || klass.private_method_defined?(name)
  end

  # :ace (DataManager), :xp (Scene_Save/Scene_Load), :vx (Scene_File with both directions), nil = unknown.
  def self.kind
    if defined?(DataManager) && DataManager.respond_to?(:make_save_contents) && DataManager.respond_to?(:extract_save_contents)
      return :ace
    end
    if defined?(Scene_Save) && defined?(Scene_Load) && has_method(Scene_Save, :write_save_data) && has_method(Scene_Load, :read_save_data)
      return :xp
    end
    if defined?(Scene_File) && has_method(Scene_File, :write_save_data) && has_method(Scene_File, :read_save_data)
      return :vx
    end
    nil
  end

  def self.scene
    if kind == :ace
      SceneManager.scene
    else
      $scene
    end
  end

  def self.problem(k)
    return 'Start or load a game first.' if $game_map.nil? || $game_system.nil?
    return 'Go back to the map first (close menus, finish the battle).' unless scene.is_a?(Scene_Map)
    begin
      interpreter = k == :xp ? $game_system.map_interpreter : $game_map.interpreter
      return 'Wait until the event ends.' if interpreter.running?
    rescue Exception
      nil
    end
    begin
      if k == :ace
        return 'Close the message first.' if $game_message.busy?
      elsif k == :vx
        return 'Close the message first.' if $game_message.visible
      else
        return 'Close the message first.' if $game_temp.message_window_showing
      end
    rescue Exception
      nil
    end
    nil
  end

  def self.where(k)
    name = ''
    if k == :ace
      begin
        name = $game_map.display_name.to_s
      rescue Exception
        name = ''
      end
    end
    name = 'Map ' + $game_map.map_id.to_s if name.empty?
    name
  rescue Exception
    ''
  end

  def self.save(path)
    k = kind
    return 'error This game saves in its own way, so NexPlay states are not available here.' if k.nil?
    trouble = problem(k)
    return 'error ' + trouble if trouble
    count = $game_system.instance_variable_get(:@save_count)
    part = path + '.part'
    File.open(part, 'wb') do |f|
      if k == :ace
        $game_system.on_before_save
        Marshal.dump(DataManager.make_save_header, f)
        Marshal.dump(DataManager.make_save_contents, f)
      elsif k == :vx
        Scene_File.new(true, false, false).send(:write_save_data, f)
      else
        Scene_Save.new.send(:write_save_data, f)
      end
    end
    # A state is not one of the game's saves: its save counter stays as it was.
    $game_system.instance_variable_set(:@save_count, count) unless count.nil?
    File.rename(part, path)
    'ok ' + where(k)
  end

  def self.load(path)
    k = kind
    return 'error This game saves in its own way, so NexPlay states are not available here.' if k.nil?
    return 'error The game is still starting.' if scene.nil?
    return 'error The state file is missing.' unless File.exist?(path)
    if k == :ace
      File.open(path, 'rb') do |f|
        Marshal.load(f)
        DataManager.extract_save_contents(Marshal.load(f))
      end
      DataManager.reload_map_if_updated if DataManager.respond_to?(:reload_map_if_updated)
      $game_system.on_after_load
      SceneManager.goto(Scene_Map)
    elsif k == :vx
      reader = Scene_File.new(false, false, false)
      File.open(path, 'rb') { |f| reader.send(:read_save_data, f) }
      $scene = Scene_Map.new
      begin
        reader.instance_variable_get(:@last_bgm).play
        reader.instance_variable_get(:@last_bgs).play
      rescue Exception
        nil
      end
    else
      reader = Scene_Load.new
      File.open(path, 'rb') { |f| reader.send(:read_save_data, f) }
      begin
        $game_system.bgm_play($game_system.playing_bgm)
        $game_system.bgs_play($game_system.playing_bgs)
      rescue Exception
        nil
      end
      $game_map.update
      $scene = Scene_Map.new
    end
    'ok'
  end
end

class << Graphics
  alias_method :nex_states_update, :update
  def update(*args)
    nex_states_update(*args)
    NexStates.tick
  end
end
