# frozen_string_literal: true

def self.version
  '0.0.30-dev'
end

def self.preview?(entity)
  entity.is_a?(Sketchup::Group) && entity.get_attribute('DraftTool', 'section_preview') == true
end

# Compatibility with the installed development loader.
def self.smoke_test
  choices = ['Rzut wektorowy', 'Przekrój techniczny']
  input = UI.inputbox(['Narzędzie'], [choices.first], [choices.join('|')], 'DraftTool')
  return 'Anulowano.' unless input
  input.first == choices.first ? run_vector : run_section
end

def self.view_height(model, require_section:)
  raise 'Najpierw zakończ edycję grupy lub komponentu.' if model.active_path
  ensure_source_view(model)
  camera = model.active_view.camera
  raise 'Ustaw widok z góry i rzut równoległy.' if camera.perspective? || camera.direction.z > -0.99999
  plane = model.entities.active_section_plane
  unless plane
    raise 'Aktywuj poziomą płaszczyznę przekroju.' if require_section
    return 0.0
  end
  a,b,c,d = plane.get_plane.map(&:to_f)
  norm = Math.sqrt(a*a+b*b+c*c)
  raise 'Przekrój musi być poziomy.' unless norm.positive? && c.abs/norm > 0.99999
  -d/c
end

def self.run_vector
  model = Sketchup.active_model
  z = view_height(model, require_section: false)
  input = UI.inputbox(['Limit powierzchni na obiekt (0 = wszystkie)', 'Zachowaj kopię diagnostyczną SKP'], [0,'Nie'], ['','Nie|Tak'], 'DraftTool – rzut wektorowy')
  return 'Anulowano.' unless input
  limit,keep_copy = input
  limit = limit.to_i
  return 'Limit nie może być ujemny.' if limit < 0
  diagnostic = Laprafal::DraftToolDiagnostics
  diagnostic.start(model, 'Rzut wektorowy', open_console: false)
  omitted = []
  if limit > 0
    audit = diagnostic.audit(model, structured: true)
    return 'Audyt niekompletny – filtrowanie przerwane, model bez zmian.' if audit[:failure]
    omitted = audit[:objects].select { |obj| obj[:faces] > limit }.sort_by { |obj| -obj[:faces] }
    diagnostic.write("FILTR | limit #{limit} pow. | pominiętych #{omitted.length}")
    omitted.each { |obj| diagnostic.write("POMINIĘTY #{obj[:name]} | #{obj[:faces]} pow.", console: false) }
  end
  result = native_vector_test(model,z,omitted,keep_copy == 'Tak')
  diagnostic.write(result)
  result
rescue StandardError, ScriptError => e
  Laprafal::DraftToolDiagnostics.write(e.full_message)
  e.message
end

def self.run_section
  model = Sketchup.active_model
  z = view_height(model, require_section: true)
  selected = model.selection.to_a.select { |e| !preview?(e) && (e.is_a?(Sketchup::Face) || e.is_a?(Sketchup::Group) || e.is_a?(Sketchup::ComponentInstance)) }
  choices = ['Geometria luzem', 'Zaznaczone ściany', 'Brak']
  tag_choices = model.layers.to_a.reject { |tag| tag == model.layers[0] || tag.name.include?('|') }.sort_by(&:name).to_h { |tag| ["Tag: #{tag.name}",tag] }
  choices.concat(tag_choices.keys)
  default = selected.empty? ? 'Geometria luzem' : 'Zaznaczone ściany'
  input = UI.inputbox(['Źródło obrysu ścian', 'Widoczne krawędzie ścian poniżej przekroju'], [default,'Tak'], [choices.join('|'),'Tak|Nie'], 'DraftTool – przekrój techniczny')
  return 'Anulowano.' unless input
  mode,below = input
  return 'Najpierw zaznacz grupy lub powierzchnie ścian na głównym poziomie modelu.' if mode == 'Zaznaczone ściany' && selected.empty?
  diagnostic = Laprafal::DraftToolDiagnostics
  diagnostic.start(model, 'Przekrój techniczny', open_console: false)
  tolerance = 0.01 / 25.4
  stats = {visited: 0, faces: 0, skipped: 0, crossing: 0, truncated: false}
  segments = []
  wall_segments = Hash.new { |h,k| h[k] = [] }
  wall_source = lambda do |path|
    root = path.first
    if mode == 'Geometria luzem' && root.is_a?(Sketchup::Face)
      :loose
    elsif mode == 'Zaznaczone ściany' && selected.include?(root)
      root.is_a?(Sketchup::Face) ? :loose : root.persistent_id
    elsif (tag = tag_choices[mode])
      index = path.index { |e| e.layer == tag }
      if index
        prefix = path.first(index+1)
        prefix.pop if prefix.last.is_a?(Sketchup::Face)
        prefix.empty? ? :loose : prefix.map(&:persistent_id)
      end
    end
  end
  diagnostic.write("ŹRÓDŁO OBRYSU | #{mode} | zaznaczonych #{selected.length}")
  started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  walk(model, model.entities, Geom::Transformation.new, [], z, tolerance, stats, segments, wall_segments, wall_source)
  diagnostic.write("PRZEKRÓJ | #{stats.inspect}")
  return 'Limit analizy przekroju – podgląd nie powstał.' if stats[:truncated]
  unique = unique_segments(segments,tolerance)
  return 'Nie znaleziono odcinków przekroju.' if unique.empty?
  projected,projection_warning = below == 'Tak' && mode != 'Brak' ?
    wall_projection(model,z,mode,selected,wall_source,unique) : [[],nil]
  stats = draw_documentation(model,unique,z,projected)
  result = documentation_summary(stats)
  result += "\nKrawędzie poniżej przekroju: #{projected.length}." if below == 'Tak'
  result += "\n#{projection_warning}" if projection_warning
  result += "\nCzas: #{(Process.clock_gettime(Process::CLOCK_MONOTONIC)-started).round(1)} s."
  result
rescue StandardError, ScriptError => e
  Laprafal::DraftToolDiagnostics.write(e.full_message)
  e.message
end

# Evaluate implementation in the same reloadable runtime namespace.
['section.rb','vector.rb','documentation.rb','publish.rb','optimize_2d.rb'].each do |name|
  path = File.join(File.dirname(__FILE__),name)
  module_eval(File.read(path,encoding: 'UTF-8'),path,1)
end

['diagnostics.rb','tag_tool.rb','menu.rb'].each do |name|
  load File.join(File.dirname(__FILE__),name)
end
Laprafal::DraftToolMenu.register(self)
