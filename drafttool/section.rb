# frozen_string_literal: true

def self.walk(model, entities, transform, path, z, tolerance, stats, segments, wall_segments, wall_source)
  current = nil
  entities.each do |entity|
    current = entity
    if stats[:visited] >= 500_000
      stats[:truncated] = true
      break
    end
    stats[:visited] += 1
    group = entity.is_a?(Sketchup::Group)
    component = entity.is_a?(Sketchup::ComponentInstance)
    face = entity.is_a?(Sketchup::Face)
    next unless group || component || face
    next if preview?(entity) || entity.hidden?
    entity_path = path + [entity]
    next unless model.drawing_element_visible?(entity_path)
    if group || component
      child_transform = transform * entity.transformation
      bounds = entity.definition.bounds
      next unless bounds.valid?
      low, high = (0..7).map { |i| bounds.corner(i).transform(child_transform).z }.minmax
      if z < low-tolerance || z > high+tolerance
        stats[:skipped] += 1
        next
      end
      traced = path.empty? || entity.definition.entities.length >= 10_000
      desc = entity_path.map { |e| Laprafal::DraftToolDiagnostics.description(e) }.join(' > ') if traced
      Laprafal::DraftToolDiagnostics.write("PRZEKRÓJ START #{desc}") if traced
      walk(model, entity.definition.entities, child_transform, entity_path, z, tolerance, stats, segments, wall_segments, wall_source)
      Laprafal::DraftToolDiagnostics.write("PRZEKRÓJ #{stats[:truncated] ? 'LIMIT' : 'OK'} #{desc}") if traced
      break if stats[:truncated]
    else
      stats[:faces] += 1
      low, high = entity.vertices.map { |v| v.position.transform(transform).z-z }.minmax
      next if low > tolerance || high < -tolerance
      next if low.abs <= tolerance && high.abs <= tolerance
      cuts = face_segments(entity, transform, z, tolerance)
      unless cuts.empty?
        stats[:crossing] += 1
        segments.concat(cuts)
        key = wall_source.call(entity_path)
        wall_segments[key].concat(cuts) if key
      end
    end
  end
rescue StandardError, ScriptError => e
  unless stats[:error_logged]
    stats[:error_logged] = true
    context = path.dup
    context << current if current && current.valid?
    names = context.map do |item|
      if item.is_a?(Sketchup::Group) || item.is_a?(Sketchup::ComponentInstance)
        Laprafal::DraftToolDiagnostics.description(item)
      else
        "#{item.typename} [PID #{item.persistent_id}]"
      end
    end
    Laprafal::DraftToolDiagnostics.write("PRZEKRÓJ BŁĄD | #{names.join(' > ')} | #{e.class}: #{e.message}")
  end
  raise
end


# Intersect all face boundary loops with the horizontal plane. Classify
# each interval's midpoint in local coordinates to respect holes/concavity.
def self.face_segments(face, transform, z, tolerance)
  points = []
  face.edges.each do |edge|
    p = edge.start.position.transform(transform)
    q = edge.end.position.transform(transform)
    dp, dq = p.z-z, q.z-z
    points << Geom::Point3d.new(p.x,p.y,z) if dp.abs <= tolerance
    points << Geom::Point3d.new(q.x,q.y,z) if dq.abs <= tolerance
    if (dp < -tolerance && dq > tolerance) || (dq < -tolerance && dp > tolerance)
      t = dp/(dp-dq)
      points << Geom::Point3d.new(p.x+(q.x-p.x)*t,p.y+(q.y-p.y)*t,z)
    end
  end
  return [] if points.length < 2
  xrange = points.map(&:x).minmax
  yrange = points.map(&:y).minmax
  axis = xrange[1]-xrange[0] >= yrange[1]-yrange[0] ? :x : :y
  ordered = []
  points.sort_by { |p| p.public_send(axis) }.each do |p|
    ordered << p if ordered.empty? || ordered.last.distance(p) > tolerance
  end
  return [] if ordered.length < 2
  inverse = transform.inverse
  accepted = [Sketchup::Face::PointInside, Sketchup::Face::PointOnEdge, Sketchup::Face::PointOnVertex]
  ordered.each_cons(2).filter_map do |p,q|
    next if p.distance(q) <= tolerance
    mid = Geom::Point3d.new((p.x+q.x)/2.0,(p.y+q.y)/2.0,z).transform(inverse)
    [p,q] if accepted.include?(face.classify_point(mid))
  end
end

def self.unique_segments(segments, tolerance)
  unique = {}
  segments.each do |p,q|
    key = [p,q].map { |v| [(v.x/tolerance).round, (v.y/tolerance).round] }.sort
    unique[key] ||= [p,q] unless key[0] == key[1]
  end
  unique.values
end

# Even-odd fill on independent wall cut contours, using a 45-degree
# orthonormal basis. Half-open intervals avoid double-counting vertices.
# Open/ambiguous rows are skipped rather than extending hatch outside walls.
def self.hatch_segments(segments, z, spacing, tolerance)
  return [[], 0] if segments.empty?
  k = Math.sqrt(0.5)
  rotated = segments.map do |p,q|
    [p,q].map { |v| [(v.x.to_f + v.y.to_f)*k, (v.y.to_f - v.x.to_f)*k] }
  end
  min,max = rotated.flatten(1).map(&:last).minmax
  first = (min/spacing - 0.37).ceil
  last = (max/spacing - 0.37).floor
  raise 'Zbyt wiele linii kreskowania. Zwiększ rozstaw.' if last-first > 10_000
  lines, odd = [], 0
  (first..last).each do |i|
    v = (i+0.37)*spacing
    hits = rotated.filter_map do |(u1,v1),(u2,v2)|
      next unless (v1 <= v && v < v2) || (v2 <= v && v < v1)
      u1 + (u2-u1)*(v-v1)/(v2-v1)
    end.sort
    if hits.length.odd?
      odd += 1
      next
    end
    hits.each_slice(2) do |u1,u2|
      next if u2-u1 <= tolerance
      lines << [Geom::Point3d.new((u1-v)*k,(u1+v)*k,z), Geom::Point3d.new((u2-v)*k,(u2+v)*k,z)]
      raise 'Zbyt wiele odcinków kreskowania. Zwiększ rozstaw.' if lines.length > 20_000
    end
  end
  [lines, odd]
end

def self.draw_preview(model, segments, z, hatch, projected=[])
  source_bounds = Geom::BoundingBox.new
  old = model.entities.grep(Sketchup::Group).select { |g| preview?(g) }
  model.entities.each do |e|
    next unless e.is_a?(Sketchup::Face) || e.is_a?(Sketchup::Edge) || e.is_a?(Sketchup::Group) || e.is_a?(Sketchup::ComponentInstance)
    next if preview?(e) || e.hidden?
    source_bounds.add(e.bounds) if e.bounds.valid?
  end
  min_x = segments.flatten.map(&:x).min
  max_x = source_bounds.valid? ? source_bounds.max.x : segments.flatten.map(&:x).max
  dx = max_x-min_x+500.mm
  model.start_operation('DraftTool – podgląd przekroju', true)
  begin
    group = model.entities.add_group
    group.name = 'DraftTool – tymczasowy podgląd przekroju'
    group.set_attribute('DraftTool','section_preview',true)
    group.set_attribute('DraftTool','source_section_z_mm',z*25.4)
    group.set_attribute('DraftTool','preview_offset_x_mm',dx*25.4)
    segments.each do |p,q|
      # Preview on the retained side of the usual top-down section.
      group.entities.add_line([p.x+dx,p.y,z-1.mm],[q.x+dx,q.y,z-1.mm])
    end
    count = group.entities.grep(Sketchup::Edge).size
    unless hatch.empty?
      hatch_group = group.entities.add_group
      hatch_group.name = 'DraftTool – kreskowanie ścian'
      hatch.each do |p,q|
        hatch_group.entities.add_line([p.x+dx,p.y,z-1.mm],[q.x+dx,q.y,z-1.mm])
      end
    end
    unless projected.empty?
      projection_group = group.entities.add_group
      projection_group.name = 'DraftTool – ściany poniżej przekroju'
      projected.each do |p,q|
        projection_group.entities.add_line([p.x+dx,p.y,z-1.mm],[q.x+dx,q.y,z-1.mm])
      end
    end
    model.entities.erase_entities(old) unless old.empty?
    model.commit_operation
    count
  rescue StandardError
    model.abort_operation
    raise
  end
end



# Hatch actual cut contours, not the projected furniture lines.
# The same preview offset is applied to both vector and hatch groups.
def self.vector_wall_hatch(model,z,mode,spacing,selected,tag,omitted)
  return [[],nil] if mode == 'Brak'
  tolerance = 0.01 / 25.4
  skipped = omitted.map { |obj| obj[:entity] }.to_h { |e| [e,true] }
  roots = model.entities.to_a.reject { |e| skipped.key?(e) || preview?(e) }
  case mode
  when 'Geometria luzem'
    roots = roots.grep(Sketchup::Face)
    source = lambda { |path| :loose }
  when 'Zaznaczone ściany'
    roots = roots.select { |e| selected.include?(e) }
    source = lambda { |path| root = path.first; root.is_a?(Sketchup::Face) ? :loose : root.persistent_id }
  else
    raise 'Nie znaleziono wybranego tagu ścian.' unless tag
    source = lambda do |path|
      index = path.index { |e| e.layer == tag }
      next nil unless index
      # Combine raw faces in the same parent; keep distinct wall instances separate.
      prefix = path.first(index+1)
      prefix.pop if prefix.last.is_a?(Sketchup::Face)
      prefix.empty? ? :loose : prefix.map(&:persistent_id)
    end
  end
  stats = {visited: 0,faces: 0,skipped: 0,crossing: 0,truncated: false}
  wall_segments = Hash.new { |h,k| h[k] = [] }
  walk(model,roots,Geom::Transformation.new,[],z,tolerance,stats,[],wall_segments,source)
  return [[], 'Nie wygenerowano kreskowania: limit analizy przekroju. Wybierz tylko grupy ścian.'] if stats[:truncated]
  hatch,rejected = [],0
  wall_segments.each_value do |cuts|
    lines,odd = hatch_segments(unique_segments(cuts,tolerance),z,spacing/25.4,tolerance)
    hatch.concat(lines)
    rejected += odd
    return [[], 'Nie wygenerowano kreskowania: przekroczono limit. Zwiększ rozstaw.'] if hatch.length > 20_000
  end
  Laprafal::DraftToolDiagnostics.write("KRESKOWANIE WEKTORÓW | #{mode} | #{hatch.length} odcinków | #{rejected} niejednoznacznych linii")
  warning = if hatch.empty?
    'Nie znaleziono zamkniętych przekrojów ścian. Wybierz właściwy tag albo zaznacz grupy ścian.'
  elsif rejected > 0
    "Kreskowanie częściowe: pominięto #{rejected} niejednoznacznych linii."
  end
  [hatch,warning]
rescue StandardError => e
  Laprafal::DraftToolDiagnostics.write("KRESKOWANIE BŁĄD | #{e.full_message}")
  [[], "Nie wygenerowano kreskowania: #{e.message}"]
end

# Supplement a true section with visible horizontal wall edges below it.
# Never ask LayOut to render furniture. Only inspect the chosen wall source.
def self.wall_projection(model,z,mode,selected,wall_source,cut_lines)
  tolerance = 0.1.mm.to_f
  minimum = 0.5.mm.to_f
  deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC)+12.0
  state = {rays: 0, visited: 0}
  candidates = []
  key_for = lambda do |p,q|
    [p,q].map { |v| [(v.x/tolerance).round,(v.y/tolerance).round] }.sort
  end
  seen = cut_lines.to_h { |p,q| [key_for.call(p,q),true] }
  guard = lambda do
    raise 'limit analizy obrysu ścian' if state[:visited] > 100_000 || state[:rays] > 2400 || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
  end
  collect_face = lambda do |face,tr,path|
    state[:visited] += 1
    guard.call if state[:visited] % 256 == 0
    return if face.hidden? || !wall_source.call(path+[face]) || !model.drawing_element_visible?(path+[face])
    normal = face.normal.transform(tr)
    return if normal.length < 1e-12 || normal.z.abs/normal.length < 0.9
    face.edges.each do |edge|
      next if edge.hidden? || edge.soft? || !model.drawing_element_visible?(path+[edge])
      p = edge.start.position.transform(tr)
      q = edge.end.position.transform(tr)
      next unless [p.z,q.z].max < z-minimum
      next if (p.z-q.z).abs > minimum
      next if Math.hypot(p.x-q.x,p.y-q.y) < minimum
      candidates << [p,q]
      raise 'limit krawędzi obrysu ścian' if candidates.length > 12_000
    end
  end
  scan = lambda do |entities,tr,path|
    guard.call
    entities.grep(Sketchup::Face).each { |face| collect_face.call(face,tr,path) }
    (entities.grep(Sketchup::Group)+entities.grep(Sketchup::ComponentInstance)).each do |e|
      next if preview?(e) || e.hidden? || !model.drawing_element_visible?(path+[e])
      next_tr = tr*e.transformation
      box = e.definition.bounds
      next unless box.valid?
      low = (0..7).map { |i| box.corner(i).transform(next_tr).z }.min
      next if low >= z-minimum
      scan.call(e.definition.entities,next_tr,path+[e])
    end
  end
  roots = model.entities.to_a
  roots = roots.select { |e| selected.include?(e) } if mode == 'Zaznaczone ściany'
  roots = roots.grep(Sketchup::Face) if mode == 'Geometria luzem'
  scan.call(roots,Geom::Transformation.new,[])
  # Prefer higher edges at the same XY position; test both sides so that
  # an edge between the sill and an opening remains visible.
  candidates.sort_by! { |p,q| -(p.z+q.z) }
  output = []
  ray_direction = Geom::Vector3d.new(0,0,-1)
  candidates.each do |p,q|
    key = key_for.call(p,q)
    next if seen[key]
    dx,dy = q.x-p.x,q.y-p.y
    length = Math.hypot(dx,dy)
    offset = 0.3.mm.to_f
    ox,oy = -dy/length*offset,dx/length*offset
    # Test three positions; keep only edges visible over their full length.
    visible = [0.2,0.5,0.8].all? do |u|
      px,py,pz = p.x+dx*u,p.y+dy*u,p.z+(q.z-p.z)*u
      [-1,1].any? do |side|
        state[:rays] += 1
        guard.call
        hit = model.raytest([Geom::Point3d.new(px+ox*side,py+oy*side,z-0.1.mm),ray_direction],true)
        hit && (hit[0].z-pz).abs <= 1.mm
      end
    end
    next unless visible
    seen[key] = true
    output << [Geom::Point3d.new(p.x,p.y,z),Geom::Point3d.new(q.x,q.y,z)]
  end
  Laprafal::DraftToolDiagnostics.write("OBRYS ŚCIAN | #{candidates.length} kandydatów | #{state[:rays]} promieni | #{output.length} odcinków")
  [output,nil]
rescue StandardError => e
  Laprafal::DraftToolDiagnostics.write("OBRYS ŚCIAN BŁĄD | #{e.full_message}")
  [[], "Pominięto dodatkowy obrys ścian: #{e.message}. Przekrój i kreskowanie bez zmian."]
end
