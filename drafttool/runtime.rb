# frozen_string_literal: true

def self.version
  '0.0.5-dev'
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
  input = UI.inputbox(['Wall hatch source', 'Hatch spacing (mm)', 'Furniture outlines', 'Sampling (mm)'], [default, 70.0, 'Yes', 10.0], [choices.join('|'), '', 'Yes|No', ''], 'DraftTool - wall hatching')
  return 'Cancelled.' unless input
  mode, spacing, furniture, sampling = input
  sampling = sampling.to_f
  return 'Sampling must be between 5 and 50 mm.' unless sampling.between?(5,50)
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
  outlines = []
  if furniture == 'Yes'
    outlines, detail = furniture_outlines(model, z, sampling/25.4, wall_source)
    report += "\n" + detail
  end
  return report + "\nPreview cancelled." unless UI.messagebox(report + "\n\nGenerate preview to the right of the model?", MB_YESNO) == IDYES
  count = draw_preview(model, unique, z, hatch, outlines)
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

def self.draw_preview(model, segments, z, hatch, outlines)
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
    unless outlines.empty?
      furniture_group = group.entities.add_group
      furniture_group.name = 'DraftTool - furniture outlines'
      outlines.each do |p,q|
        furniture_group.entities.add_line([p.x+dx,p.y,z-1.mm],[q.x+dx,q.y,z-1.mm])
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


# First-pass top-view silhouette extraction. Only complete root-level
# furniture instances below the section are considered in this prototype.
# Sample triangle coverage with a depth buffer, then vectorize boundaries.
def self.furniture_outlines(model, z, step, wall_source)
  started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  roots = model.entities.select do |e|
    next false unless e.is_a?(Sketchup::Group) || e.is_a?(Sketchup::ComponentInstance)
    next false if preview?(e) || e.hidden? || wall_source.call([e])
    next false unless model.drawing_element_visible?([e])
    e.bounds.valid? && e.bounds.max.z.to_f <= z + 0.01/25.4
  end
  return [[], 'Furniture: no complete groups/components below section.'] if roots.empty?
  bounds = Geom::BoundingBox.new
  roots.each { |e| bounds.add(e.bounds) }
  # Bound memory and work; disclose effective resolution if coarsened.
  step = [step, bounds.width.to_f/600.0, bounds.height.to_f/600.0].max
  x0 = bounds.min.x.to_f - step
  y0 = bounds.min.y.to_f - step
  w = (bounds.width.to_f/step).ceil + 3
  h = (bounds.height.to_f/step).ceil + 3
  labels = Array.new(w*h, 0)
  depths = Array.new(w*h, -Float::INFINITY)
  stats = {faces: 0, triangles: 0, samples: 0, visited: 0}
  roots.each_with_index do |root,i|
    project_faces(model, root.definition.entities, root.transformation, [root], stats) do |a,b,c|
      raster_triangle(a,b,c, i+1, x0,y0,step,w,h,labels,depths,stats)
    end
  end
  chains = grid_boundaries(labels,w,h)
  outlines = []
  chains.each do |chain|
    next if chain.length < 2
    pts = chain.map { |v| [v % (w+1), v / (w+1)] }
    pts = simplify_grid(pts, 0.85)
    pts.each_cons(2) do |p,q|
      next if p == q
      outlines << [Geom::Point3d.new(x0+p[0]*step,y0+p[1]*step,z),
                   Geom::Point3d.new(x0+q[0]*step,y0+q[1]*step,z)]
    end
  end
  elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC)-started
  [outlines, "Furniture roots: #{roots.length}\nFurniture faces: #{stats[:faces]}\nFurniture triangles: #{stats[:triangles]}\nEffective sampling: #{(step*25.4).round(2)} mm\nFurniture outline segments: #{outlines.length}\nFurniture time: #{elapsed.round(3)} s"]
rescue RuntimeError => e
  raise unless e.message.start_with?('Furniture limit:')
  [[], e.message + ' (cut and hatch only)']
end

def self.project_faces(model, entities, transform, path, stats, &block)
  entities.each do |e|
    stats[:visited] += 1
    raise 'Furniture limit: too many entities' if stats[:visited] > 1_000_000
    group = e.is_a?(Sketchup::Group) || e.is_a?(Sketchup::ComponentInstance)
    next unless group || e.is_a?(Sketchup::Face)
    next if e.hidden? || preview?(e)
    ep = path + [e]
    next unless model.drawing_element_visible?(ep)
    if group
      project_faces(model,e.definition.entities,transform*e.transformation,ep,stats,&block)
    else
      stats[:faces] += 1
      mesh = e.mesh(0)
      points = mesh.points.map do |p|
        v = p.transform(transform)
        [v.x.to_f,v.y.to_f,v.z.to_f]
      end
      mesh.polygons.each do |poly|
        ids = poly.map { |i| i.abs-1 }
        next if ids.length < 3
        (1...ids.length-1).each do |i|
          stats[:triangles] += 1
          raise 'Furniture limit: too many triangles' if stats[:triangles] > 400_000
          block.call(points[ids[0]],points[ids[i]],points[ids[i+1]])
        end
      end
    end
  end
end

def self.raster_triangle(a,b,c,label,x0,y0,step,w,h,labels,depths,stats)
  ax,ay,az = a; bx,by,bz = b; cx,cy,cz = c
  den = (by-cy)*(ax-cx)+(cx-bx)*(ay-cy)
  return if den.abs < 1e-10
  xmin = [0,(([ax,bx,cx].min-x0)/step-0.5).ceil].max
  xmax = [w-1,(([ax,bx,cx].max-x0)/step-0.5).floor].min
  ymin = [0,(([ay,by,cy].min-y0)/step-0.5).ceil].max
  ymax = [h-1,(([ay,by,cy].max-y0)/step-0.5).floor].min
  return if xmin>xmax || ymin>ymax
  stats[:samples] += (xmax-xmin+1)*(ymax-ymin+1)
  raise 'Furniture limit: too many raster samples' if stats[:samples] > 15_000_000
  (ymin..ymax).each do |iy|
    y = y0+(iy+0.5)*step
    (xmin..xmax).each do |ix|
      x = x0+(ix+0.5)*step
      u = ((by-cy)*(x-cx)+(cx-bx)*(y-cy))/den
      v = ((cy-ay)*(x-cx)+(ax-cx)*(y-cy))/den
      t = 1-u-v
      next if u < -1e-8 || v < -1e-8 || t < -1e-8
      zz = u*az+v*bz+t*cz
      idx = iy*w+ix
      if zz > depths[idx]
        depths[idx] = zz
        labels[idx] = label
      end
    end
  end
end

# One undirected edge for every visible change of root instance ID.
# Trace chains between junctions, then any remaining closed loops.
def self.grid_boundaries(labels,w,h)
  stride = w+1
  adj = Hash.new { |hash,key| hash[key] = [] }
  add = lambda do |a,b|
    adj[a] << b
    adj[b] << a
  end
  (0...h).each do |y|
    (0...w).each do |x|
      id = labels[y*w+x]
      v = y*stride+x
      if x == 0
        add.call(v,v+stride) if id != 0
      elsif id != labels[y*w+x-1]
        add.call(v,v+stride)
      end
      add.call(v+1,v+1+stride) if x == w-1 && id != 0
      if y == 0
        add.call(v,v+1) if id != 0
      elsif id != labels[(y-1)*w+x]
        add.call(v,v+1)
      end
      add.call(v+stride,v+stride+1) if y == h-1 && id != 0
    end
  end
  used = {}
  chains = []
  trace = lambda do |a,b|
    chain = [a]
    prev,cur = a,b
    loop do
      key = [prev,cur].minmax
      break if used[key]
      used[key] = true
      chain << cur
      break if cur == a || adj[cur].length != 2
      nxt = adj[cur].find { |v| v != prev }
      break unless nxt
      prev,cur = cur,nxt
    end
    chains << chain
  end
  adj.each { |a,ns| ns.each { |b| trace.call(a,b) unless used[[a,b].minmax] } if ns.length != 2 }
  adj.each { |a,ns| ns.each { |b| trace.call(a,b) unless used[[a,b].minmax] } }
  chains
end

# Douglas-Peucker simplification in sample-grid units. Closed contours
# are split into two chains so their start/end coincidence is harmless.
def self.simplify_grid(pts,epsilon)
  return pts if pts.length <= 2
  if pts.first == pts.last
    far = (1...pts.length-1).max_by { |i| (pts[i][0]-pts[0][0])**2+(pts[i][1]-pts[0][1])**2 }
    return pts unless far
    return simplify_grid(pts[0..far],epsilon)[0...-1]+simplify_grid(pts[far..-1],epsilon)
  end
  keep = {0=>true,pts.length-1=>true}
  stack = [[0,pts.length-1]]
  until stack.empty?
    lo,hi = stack.pop
    a,b = pts[lo],pts[hi]
    dx,dy = b[0]-a[0],b[1]-a[1]
    len = dx*dx+dy*dy
    far,maxdist = nil,epsilon*epsilon
    (lo+1...hi).each do |i|
      px,py = pts[i][0]-a[0],pts[i][1]-a[1]
      t = len.zero? ? 0.0 : [[(px*dx+py*dy).to_f/len,0.0].max,1.0].min
      d = (px-t*dx)**2+(py-t*dy)**2
      if d > maxdist
        far,maxdist = i,d
      end
    end
    if far
      keep[far] = true
      stack << [lo,far] << [far,hi]
    end
  end
  keep.keys.sort.map { |i| pts[i] }
end
