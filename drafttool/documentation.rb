# frozen_string_literal: true

def self.documentation_page(model)
  model.pages.find { |p| p.get_attribute('DraftTool','documentation_scene') == true }
end

def self.documentation_group(model)
  model.entities.grep(Sketchup::Group).find { |g| g.get_attribute('DraftTool','documentation_group') == true }
end

def self.documentation_tag(model)
  existing = model.layers.find { |tag| tag.get_attribute('DraftTool','documentation_tag') == true }
  return existing if existing
  name = 'DT – Rzut podstawowy'
  i = 2
  while model.layers[name]
    name = "DT – Rzut podstawowy (#{i})"
    i += 1
  end
  tag = model.layers.add(name)
  tag.set_attribute('DraftTool','documentation_tag',true)
  tag.page_behavior = LAYER_HIDDEN_BY_DEFAULT | LAYER_IS_HIDDEN_ON_NEW_PAGES
  # Only alter the new tag in other scenes, never their original model tags.
  model.pages.each { |p| p.set_visibility(tag,false) if p.use_hidden_layers? }
  tag
end

def self.edge_key(p,q)
  step = 0.01.mm.to_f
  [p,q].map { |v| [(v.x/step).round,(v.y/step).round,(v.z/step).round] }.sort
end

# Reconcile generated edges by stable coordinates; retain existing entities
# when endpoints match, instead of erasing and recreating the whole group.
def self.sync_documentation_edges(group,lines,dx,level)
  entities = group.entities
  desired = {}
  lines.each do |p,q|
    a = Geom::Point3d.new(p.x+dx,p.y,level)
    b = Geom::Point3d.new(q.x+dx,q.y,level)
    key = edge_key(a,b)
    desired[key] ||= [a,b] unless key[0] == key[1]
  end
  kept = 0
  stale = []
  entities.grep(Sketchup::Edge).each do |edge|
    key = edge_key(edge.start.position,edge.end.position)
    if desired.delete(key)
      kept += 1
    else
      stale << edge
    end
  end
  entities.erase_entities(stale) unless stale.empty?
  added = 0
  desired.each_value do |a,b|
    edge = entities.add_line(a,b)
    raise 'Nie udało się dodać krawędzi rzutu.' unless edge && edge.valid?
    added += 1
  end
  {kept: kept, removed: stale.length, added: added, total: entities.grep(Sketchup::Edge).length}
end

def self.configure_documentation_scene(model,group,tag)
  page = documentation_page(model)
  first = page.nil?
  if first
    # Capture an inactive root section plane for the document view, restore
    # the user's source cut immediately after creation.
    plane = model.entities.active_section_plane
    begin
      model.entities.active_section_plane = nil if plane
      flags = PAGE_USE_CAMERA | PAGE_USE_HIDDEN_GEOMETRY | PAGE_USE_HIDDEN_OBJECTS |
              PAGE_USE_LAYER_VISIBILITY | PAGE_USE_SECTION_PLANES | PAGE_USE_RENDERING_OPTIONS
      page = model.pages.add('DT – Rzut podstawowy',flags)
      raise 'Nie udało się utworzyć sceny dokumentacji.' unless page
      page.set_attribute('DraftTool','documentation_scene',true)
      page.include_in_animation = false
      raise 'Nie udało się zapisać ustawień sceny.' unless page.update(flags)
    ensure
      model.entities.active_section_plane = plane if plane
    end
    bounds = group.bounds
    center = bounds.center
    height = [(bounds.max.y-bounds.min.y).to_f,(bounds.max.x-bounds.min.x).to_f,1000.mm.to_f].max*1.15
    cam = page.camera
    cam.set(Geom::Point3d.new(center.x,center.y,center.z+height*2),center,Geom::Vector3d.new(0,1,0))
    cam.perspective = false
    cam.height = height
  end
  page.use_hidden_geometry = true
  page.use_hidden_objects = true
  page.use_hidden_layers = true
  page.set_visibility(tag,true)
  # Isolate all model roots including loose, untagged geometry without
  # changing the actual hidden flags or re-tagging the source model.
  model.entities.each do |e|
    next unless e.is_a?(Sketchup::Drawingelement)
    visible = e == group
    page.set_drawingelement_visibility(e,visible)
    unless page.get_drawingelement_visibility(e) == visible
      raise "Nie udało się odizolować elementu #{e.typename} w scenie DT."
    end
  end
  page
end

def self.draw_documentation(model,segments,z,projected=[])
  group = documentation_group(model)
  legacy = model.entities.grep(Sketchup::Group).select { |g| preview?(g) && g != group }
  lines = unique_segments(segments+projected,0.01.mm.to_f)
  raise 'Brak geometrii do zapisu.' if lines.empty?
  raise 'Grupa dokumentacji jest zablokowana.' if group && group.locked?
  raise 'Nie udało się rozpocząć aktualizacji rzutu.' unless model.start_operation('DraftTool – aktualizacja rzutu',true)
  begin
    tag = documentation_tag(model)
    if group
      dx = group.get_attribute('DraftTool','offset_x_in')
      level = group.get_attribute('DraftTool','drawing_z_in')
      raise 'Brak zapisanej pozycji rzutu.' unless dx.is_a?(Numeric) && level.is_a?(Numeric)
    else
      source = Geom::BoundingBox.new
      model.entities.each do |e|
        next if preview?(e) || !e.is_a?(Sketchup::Drawingelement) || e.is_a?(Sketchup::SectionPlane)
        source.add(e.bounds) if e.bounds.valid?
      end
      min_x = lines.flatten.map(&:x).min
      dx = (source.valid? ? source.max.x : lines.flatten.map(&:x).max)-min_x+500.mm
      level = z-1.mm
      group = model.entities.add_group
      group.name = 'DT – Rzut podstawowy'
      group.set_attribute('DraftTool','section_preview',true)
      group.set_attribute('DraftTool','documentation_group',true)
      group.set_attribute('DraftTool','offset_x_in',dx.to_f)
      group.set_attribute('DraftTool','drawing_z_in',level.to_f)
    end
    group.layer = tag
    group.hidden = false
    tag.visible = true
    stats = sync_documentation_edges(group,lines,dx,level)
    group.set_attribute('DraftTool','source_section_z_mm',z*25.4)
    model.entities.erase_entities(legacy) unless legacy.empty?
    page = configure_documentation_scene(model,group,tag)
    model.commit_operation
    model.active_view.invalidate
    Laprafal::DraftToolDiagnostics.write("DOKUMENTACJA | #{stats.inspect} | scena #{page.name}")
    stats.merge(scene: page.name)
  rescue Exception
    model.abort_operation
    raise
  end
end

def self.documentation_summary(stats)
  "Scena: #{stats[:scene]}\nKrawędzie: #{stats[:total]} (zachowane #{stats[:kept]}, nowe #{stats[:added]}, usunięte #{stats[:removed]}).\nZapisz SKP i zaktualizuj odniesienie w LayOut."
end

def self.ensure_source_view(model)
  page = documentation_page(model)
  if page && model.pages.selected_page == page
    raise 'Przejdź do sceny źródłowej modelu 3D, ustaw widok i uruchom generowanie ponownie.'
  end
end
