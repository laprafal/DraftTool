# frozen_string_literal: true
require 'sketchup.rb'

module Laprafal
  module DraftToolLineTool
    extend self

    def instance?(entity)
      entity.is_a?(Sketchup::Group) || entity.is_a?(Sketchup::ComponentInstance)
    end

    def run
      model = Sketchup.active_model
      return UI.messagebox('Zakończ edycję grupy lub komponentu.') if model.active_path
      selected = model.selection.to_a.select { |e| instance?(e) && !e.locked? && e.get_attribute('DraftTool','section_preview') != true && !e.get_attribute('DraftTool','line_test') }
      return UI.messagebox('Zaznacz jeden komponent lub grupę, np. stół z krzesłami.') unless selected.length == 1
      source = selected.first
      options = UI.inputbox(['Kąt uproszczenia (°)', 'Metoda'], [20.0, 'Zmiękcz'], ['', 'Zmiękcz|Ukryj'], 'LineTool – optymalizacja linii')
      return unless options
      angle, method = options
      angle = angle.to_f
      return UI.messagebox('Kąt musi wynosić od 0 do 60°.') unless angle.between?(0,60)
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      stats = {edges:0, visible:0, changed:0, faces:0, definitions:0, reused:0, locked:0}
      copies = {}
      model.start_operation('LineTool – kopia testowa',true)
      begin
        dx = model.bounds.max.x.to_f-source.bounds.min.x.to_f+500.mm
        shift = Geom::Transformation.translation([dx,0,0])
        copy = if source.is_a?(Sketchup::Group)
          g = source.copy
          g.transformation = shift*source.transformation
          g
        else
          g = model.entities.add_instance(source.definition,shift*source.transformation)
          g.material = source.material
          g.layer = source.layer
          g
        end
        copy.name = 'LineTool – kopia testowa'
        copy.set_attribute('DraftTool','line_test',true)
        copy.set_attribute('DraftTool','source_pid',source.persistent_id)
        clean_instance(copy,angle*Math::PI/180.0,method,stats,copies)
        model.commit_operation
      rescue StandardError, ScriptError => e
        model.abort_operation
        return UI.messagebox("LineTool: #{e.message}\nOperację cofnięto.")
      end
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC)-started
      model.selection.clear
      model.selection.add(copy)
      report = ["LineTool 0.1 – kopia testowa",
        "Krawędzie w analizowanych definicjach: #{stats[:edges]}",
        "Powierzchnie: #{stats[:faces]}",
        "Widoczne twarde krawędzie przed: #{stats[:visible]}",
        "Widoczne twarde krawędzie po: #{stats[:visible]-stats[:changed]}",
        "Zmienione krawędzie: #{stats[:changed]}",
        "Unikalne definicje: #{stats[:definitions]} | użycia kopii definicji: #{stats[:reused]}",
        "Pominięte zablokowane instancje: #{stats[:locked]}",
        "Czas: #{elapsed.round(3)} s",
        "Kopia znajduje się po prawej. Oryginał bez zmian.",
        "Liczba wielokątów nie została zmniejszona."].join("\n")
      puts "[LineTool] #{report}"
      UI.messagebox(report)
    end

    def clean_instance(instance,angle,method,stats,copies)
      if instance.locked?
        stats[:locked] += 1
        return
      end
      old = instance.definition
      if instance.is_a?(Sketchup::ComponentInstance) && copies.key?(old)
        instance.definition = copies.fetch(old)
        stats[:reused] += 1
        return
      end
      instance.make_unique
      definition = instance.definition
      # Never edit a definition still shared with a source instance.
      raise 'Nie udało się odizolować definicji kopii.' if definition == old && old.instances.length > 1
      entities = definition.entities
      stats[:definitions] += 1
      edges = entities.grep(Sketchup::Edge)
      stats[:edges] += edges.length
      raise 'Limit 2 mln krawędzi w kopiach definicji.' if stats[:edges] > 2_000_000
      stats[:faces] += entities.grep(Sketchup::Face).length
      edges.each do |edge|
        next if edge.hidden? || edge.soft?
        stats[:visible] += 1
        faces = edge.faces
        next unless faces.length == 2
        a,b = faces
        next if a.hidden? || b.hidden?
        next unless a.material == b.material && a.back_material == b.back_material && a.layer == b.layer
        next if a.normal.angle_between(b.normal) > angle+1e-8
        if method == 'Ukryj'
          edge.hidden = true
        else
          edge.soft = true
        end
        stats[:changed] += 1
      end
      entities.to_a.each do |child|
        clean_instance(child,angle,method,stats,copies) if instance?(child)
      end
      copies[old] = definition if instance.is_a?(Sketchup::ComponentInstance)
    end

    unless @registered
      UI.menu('Extensions').add_item('LineTool – optymalizacja linii') { Laprafal::DraftToolLineTool.run }
      @registered = true
    end
  end
end
