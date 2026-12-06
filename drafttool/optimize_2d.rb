# frozen_string_literal: true

# Conservative reduction of imported, planar, wire-only drawings.
# No changes to faces, curves, shared definitions, or unselected branches.
def self.optimize_2d
  model = Sketchup.active_model
  chosen = model.selection.to_a
  return 'Zaznacz linie lub grupę zaimportowanego rysunku 2D.' if chosen.empty?
  if Array(model.active_path).any? { |i| i.locked? || i.definition.instances.length != 1 }
    return 'Otwarta grupa lub komponent jest zablokowany albo współdzielony. Pracuj na niezależnej kopii.'
  end
  input = UI.inputbox(['Operacja'], ['Analiza bez zmian'], ['Analiza bez zmian|Scal odcinki współliniowe'], 'DraftTool – optymalizacja 2D')
  return 'Anulowano.' unless input
  apply = input.first == 'Scal odcinki współliniowe'
  started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  deadline = started+45
  guard = lambda do
    raise 'Limit czasu analizy. Zaznacz mniejszy fragment rysunku.' if Process.clock_gettime(Process::CLOCK_MONOTONIC)>deadline
  end
  contexts = []
  skipped = Hash.new(0)
  gather = lambda do |entities,items|
    guard.call
    edges = items.grep(Sketchup::Edge)
    if !edges.empty?
      if entities.grep(Sketchup::Face).any? || entities.grep(Sketchup::Dimension).any? || entities.grep(Sketchup::Text).any?
        skipped[:protected] += edges.length
      else
        contexts << [entities,edges]
      end
    end
    items.each do |e|
      next unless e.is_a?(Sketchup::Group) || e.is_a?(Sketchup::ComponentInstance)
      if e.locked? || e.hidden? || e.definition.instances.length != 1 || preview?(e)
        skipped[:instances] += 1
        next
      end
      child = e.definition.entities
      gather.call(child,child.to_a)
    end
  end
  gather.call(model.active_entities,chosen)
  total = contexts.sum { |_,edges| edges.length }+skipped[:protected]
  return 'Brak obsługiwanych linii 2D w zaznaczeniu. Otwórz niezależną grupę DXF i zaznacz linie.' if total.zero?
  raise 'Limit 500 000 zaznaczonych krawędzi. Wybierz mniejszy fragment.' if total>500_000
  plans = []
  eligible_total = 0
  contexts.each do |entities,edges|
    guard.call
    plan,eligible = optimize_2d_plan(edges,guard)
    eligible_total += eligible
    plans << [entities,plan] unless plan.empty?
  end
  chains = plans.sum { |_,plan| plan.length }
  old_count = plans.sum { |_,plan| plan.sum { |row| row[:edges].length } }
  reduction = old_count-chains
  report = "Zaznaczone krawędzie: #{total}\nKwalifikujące się proste: #{eligible_total}\nŁańcuchy do scalenia: #{chains}\nMożliwa redukcja: #{reduction} (#{(100.0*reduction/total).round(2)}%)"
  report += "\nPominięte krawędzie w kontekstach z powierzchniami/opisami: #{skipped[:protected]}" if skipped[:protected]>0
  report += "\nPominięte grupy/komponenty: #{skipped[:instances]}" if skipped[:instances]>0
  report += "\nCzas analizy: #{(Process.clock_gettime(Process::CLOCK_MONOTONIC)-started).round(2)} s."
  return report+"\nModel bez zmian." unless apply && reduction>0
  return 'Anulowano.' unless UI.messagebox(report+"\n\nScalić odcinki? Można cofnąć jedną operacją.",MB_YESNO)==IDYES
  raise 'Nie udało się rozpocząć operacji.' unless model.start_operation('DraftTool – scalanie prostych 2D',true)
  begin
    actual = 0
    plans.each do |entities,plan|
      before = entities.grep(Sketchup::Edge).length
      remove = plan.flat_map { |row| row[:edges] }
      raise 'Geometria zmieniła się od czasu analizy.' unless remove.all?(&:valid?)
      entities.erase_entities(remove)
      plan.each do |row|
        edge = entities.add_line(row[:a],row[:b])
        raise 'Nie udało się odtworzyć pełnego odcinka.' unless edge && edge.valid? &&
          ((edge.start.position.distance(row[:a])<0.0001.mm && edge.end.position.distance(row[:b])<0.0001.mm) ||
           (edge.start.position.distance(row[:b])<0.0001.mm && edge.end.position.distance(row[:a])<0.0001.mm))
        edge.layer = row[:layer]
        edge.material = row[:material]
      end
      delta = before-entities.grep(Sketchup::Edge).length
      expected = remove.length-plan.length
      raise "Niezgodna redukcja (#{delta}, oczekiwano #{expected})." unless delta==expected
      actual += delta
    end
    model.commit_operation
    model.active_view.invalidate
    report+"\nUsunięto nadmiarowych odcinków: #{actual}.\nCofnij: Ctrl+Z."
  rescue StandardError
    model.abort_operation
    raise
  end
rescue StandardError => e
  puts "[DraftTool 2D] #{e.full_message}"
  "Optymalizacja przerwana: #{e.message}\nZmiany operacji zostały cofnięte albo nie rozpoczęto edycji."
end

def self.optimize_2d_plan(edges,guard)
  tolerance = 0.0001.mm.to_f
  data = {}
  vertices = {}
  edges.each_with_index do |edge,i|
    guard.call if i%512==0
    next if !edge.valid? || edge.hidden? || edge.soft? || edge.smooth? || edge.curve || !edge.faces.empty? || edge.attribute_dictionaries
    a,b = edge.start,edge.end
    p,q = a.position,b.position
    next if (p.z-q.z).abs>tolerance || p.distance(q)<tolerance
    data[edge] = {a:a,b:b,layer:edge.layer,material:edge.material}
    vertices[a] = true
    vertices[b] = true
  end
  joins = {}
  vertices.each_key.with_index do |vertex,i|
    guard.call if i%512==0
    around = vertex.edges
    next unless around.length==2 && around.all? { |e| data.key?(e) }
    e,f = around
    d,h = data[e],data[f]
    next unless d[:layer]==h[:layer] && d[:material]==h[:material]
    a = (d[:a]==vertex ? d[:b] : d[:a]).position
    b = (h[:a]==vertex ? h[:b] : h[:a]).position
    mid = vertex.position
    u,v = a-mid,b-mid
    next unless u.dot(v)<0
    next unless mid.distance_to_line([a,b])<=tolerance
    joins[[e,vertex]] = f
    joins[[f,vertex]] = e
  end
  visited = {}
  plan = []
  data.each.with_index do |(edge,d),i|
    guard.call if i%512==0
    next if visited[edge]
    # Start at a chain endpoint, not inside a straight chain.
    vertex = [d[:a],d[:b]].find { |v| !joins.key?([edge,v]) }
    next unless vertex
    first = vertex
    chain = []
    points = [first.position]
    current = edge
    loop do
      break if visited[current]
      visited[current] = true
      chain << current
      info = data[current]
      vertex = info[:a]==vertex ? info[:b] : info[:a]
      points << vertex.position
      next_edge = joins[[current,vertex]]
      break unless next_edge
      current = next_edge
      guard.call if chain.length%512==0
    end
    next unless chain.length>1
    a,b = points.first,points.last
    next if a.distance(b)<=tolerance
    # Recheck the whole chain: locally almost-collinear segments must
    # not accumulate into a curved line or double back.
    direction = b-a
    prev = -1.0
    valid = points.all? do |p|
      t = (p-a).dot(direction)/direction.length**2
      good = t>=prev && t>=-1e-10 && t<=1.0+1e-10 && p.distance_to_line([a,b])<=tolerance
      prev = t
      good
    end
    next unless valid
    plan << {edges:chain,a:a,b:b,layer:d[:layer],material:d[:material]}
  end
  [plan,data.length]
end
