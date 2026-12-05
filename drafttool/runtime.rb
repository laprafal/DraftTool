# frozen_string_literal: true

def self.version
  '0.0.2-dev'
end

# Read-only probe. The stable loader calls this through its existing Smoke test.
def self.smoke_test
  model = Sketchup.active_model
  plane = model.entities.active_section_plane
  camera = model.active_view.camera
  direction = camera.direction
  lines = [
    "DraftTool #{version} OK",
    "SketchUp #{Sketchup.version}",
    "Model: #{model.title}",
    "Root entities: #{model.entities.length}",
    "Projection: #{camera.perspective? ? 'Perspective' : 'Parallel'}",
    "Camera Z: #{direction.z.round(4)}",
    "Section cuts displayed: #{model.rendering_options['DisplaySectionCuts']}"
  ]

  if model.active_path
    return (lines + ['Close group/component editing before the section test.']).join("\n")
  end
  unless plane
    return (lines + ['No active root section plane. Add and activate a horizontal section outside groups.']).join("\n")
  end

  a, b, c, d = plane.get_plane.map(&:to_f)
  norm = Math.sqrt(a * a + b * b + c * c)
  unless norm.positive? && c.abs / norm > 0.99999
    return (lines + ['Active section is not horizontal.']).join("\n")
  end
  z = -d / c
  lines << "Section Z: #{(z * 25.4).round(2)} mm"

  stats = { visited: 0, groups: 0, components: 0, faces: 0, crossing: 0, coplanar: 0, truncated: false }
  started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  walk(model, model.entities, Geom::Transformation.new, [], z, stats)
  elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
  lines.concat([
    "Visible groups: #{stats[:groups]}",
    "Visible component instances: #{stats[:components]}",
    "Visible faces: #{stats[:faces]}",
    "Faces crossing section: #{stats[:crossing]}",
    "Faces coplanar with section: #{stats[:coplanar]}",
    "Visited entities: #{stats[:visited]}",
    "Scan time: #{elapsed.round(3)} s",
    "Scan complete: #{!stats[:truncated]}",
    'Read-only; no model changes. Visibility here means tag/object visibility, not occlusion.'
  ]).join("\n")
end

def self.walk(model, entities, transform, path, z, stats)
  tolerance = 0.01 / 25.4
  entities.each do |entity|
    if stats[:visited] >= 100_000
      stats[:truncated] = true
      break
    end
    stats[:visited] += 1
    group = entity.is_a?(Sketchup::Group)
    component = entity.is_a?(Sketchup::ComponentInstance)
    face = entity.is_a?(Sketchup::Face)
    next unless group || component || face

    entity_path = path + [entity]
    next if entity.hidden?
    next unless model.drawing_element_visible?(entity_path)

    if group || component
      stats[group ? :groups : :components] += 1
      walk(model, entity.definition.entities, transform * entity.transformation, entity_path, z, stats)
      break if stats[:truncated]
    else
      stats[:faces] += 1
      distances = entity.vertices.map { |vertex| vertex.position.transform(transform).z - z }
      low, high = distances.minmax
      if low < -tolerance && high > tolerance
        stats[:crossing] += 1
      elsif low.abs <= tolerance && high.abs <= tolerance
        stats[:coplanar] += 1
      end
    end
  end
end
