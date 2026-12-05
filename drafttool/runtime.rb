# frozen_string_literal: true

def self.version
  '0.0.4-dev'
end

def self.preview?(entity)
  entity.is_a?(Sketchup::Group) && entity.get_attribute('DraftTool', 'section_preview') == true
end

def self.smoke_test
  model = Sketchup.active_model
  plane = model.entities.active_section_plane
  return 'Close group/component editing first.' if model.active_path
  return 'Activate a horizontal section plane at model root.' unless plane
  camera = model.active_view.camera
  return 'Set Top view and Parallel Projection first.' if camera.perspective? || camera.direction.z > -0.99999
  a, b, c, d = plane.get_plane.map(&:to_f)
  norm = Math.sqrt(a*a + b*b + c*c)
  return 'Section must be horizontal.' unless norm.positive? && c.abs/norm > 0.99999
  z = -d/c
  tolerance = 0.01 / 25.4
  stats = {visited: 0, faces: 0, skipped: 0, crossing: 0, truncated: false}
  segments = []
  selected = model.selection.to_a.select { |e| !preview?(e) && (e.is_a?(Sketchup::Face) || e.is_a?(Sketchup::Group) || e.is_a?(Sketchup::ComponentInstance)) }
  choices = ['Loose root faces', 'Selected walls', 'None']
  default = selected.empty? ? choices[0] : choices[1]
  input = UI.inputbox(['Wall hatch source', 'Hatch spacing (mm)'], [default, 70.0], [choices.join('|'), ''], 'DraftTool - wall hatching')
  return 'Cancelled.' unless input
  mode, spacing = input
  spacing = spacing.to_f
  return 'Hatch spacing must be between 10 and 500 mm.' unless spacing.between?(10,500)
  return 'Select wall groups or wall faces at model root first.' if mode == choices[1] && selected.empty?
  wall_segments = Hash.new { |h,k| h[k] = [] }
  wall_source = lambda do |path|
    root = path.first
    if mode == choices[0] && root.is_a?(Sketchup::Face)
      :loose
    elsif mode == choices[1] && selected.include?(root)
      root.is_a?(Sketchup::Face) ? :loose : root.persistent_id
    end
  end
  started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  walk(model, model.entities, Geom::Transformation.new, [], z, tolerance, stats, segments, wall_segments, wall_source)
  elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
  unique = unique_segments(segments, tolerance)
  report = [
    "DraftTool #{version}",
    "Section Z: #{(z*25.4).round(2)} mm",
    "Visited entities: #{stats[:visited]}",
    "Skipped groups/components outside section: #{stats[:skipped]}",
    "Faces checked: #{stats[:faces]}",
    "Faces intersecting section: #{stats[:crossing]}",
    "Unique cut segments: #{unique.size}",
    "Scan time: #{elapsed.round(3)} s",
    "Scan complete: #{!stats[:truncated]}"
  ].join("\n")
  return report + "\nLimit reached. No preview generated." if stats[:truncated]
  return report + "\nNo intersection segments found." if unique.empty?
  hatch, rejected = [], 0
  wall_segments.each_value do |cuts|
    lines, odd = hatch_segments(unique_segments(cuts, tolerance), z, spacing / 25.4, tolerance)
    hatch.concat(lines)
    rejected += odd
    return report + "\nHatch limit exceeded. Increase spacing." if hatch.length > 20_000
  end
  report += "\nHatch segments: #{hatch.length}\nAmbiguous hatch rows skipped: #{rejected}"
  report += "\nNo wall cuts found for selected source." if wall_segments.empty? && mode != 'None'
  return report + "\nPreview cancelled." unless UI.messagebox(report + "\n\nGenerate preview to the right of the model?", MB_YESNO) == IDYES
  count = draw_preview(model, unique, z, hatch)
  report + "\nPreview created: #{count} contour edges. Zoom Extents to see it. Undo restores the previous state."
end

def self.walk(model, entities, transform, path, z, tolerance, stats, segments, wall_segments, wall_source)
  entities.each do |entity|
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
      walk(model, entity.definition.entities, child_transform, entity_path, z, tolerance, stats, segments, wall_segments, wall_source)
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
  raise 'Too many hatch rows. Increase spacing.' if last-first > 10_000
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
      raise 'Too many hatch segments. Increase spacing.' if lines.length > 20_000
    end
  end
  [lines, odd]
end

def self.draw_preview(model, segments, z, hatch)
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
  model.start_operation('DraftTool cut preview', true)
  begin
    group = model.entities.add_group
    group.name = 'DraftTool - temporary section preview'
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
      hatch_group.name = 'DraftTool - wall hatch'
      hatch.each do |p,q|
        hatch_group.entities.add_line([p.x+dx,p.y,z-1.mm],[q.x+dx,q.y,z-1.mm])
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
