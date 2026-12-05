# frozen_string_literal: true

module Laprafal
  module DraftToolTagTool
    extend self

    def instances(entities)
      entities.grep(Sketchup::Group) + entities.grep(Sketchup::ComponentInstance)
    end

    def preview?(e)
      e.is_a?(Sketchup::Group) && e.get_attribute('DraftTool', 'section_preview') == true
    end

    def plan(model)
      base = model.layers[0]
      contexts = {}
      children = {}
      queue = []
      roots = instances(model.entities).reject { |e| preview?(e) }
      roots.each { |e| queue << [e.definition, e.layer, e.locked?] }
      cursor = 0
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 30.0
      while cursor < queue.length
        raise 'Przekroczono limit analizy hierarchii. Nic nie zmieniono.' if cursor > 250_000 || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
        definition, tag, locked = queue[cursor]
        cursor += 1
        key = [tag, locked]
        uses = (contexts[definition] ||= {})
        next if uses.key?(key)
        uses[key] = true
        nested = (children[definition] ||= instances(definition.entities))
        nested.each do |e|
          queue << [e.definition, e.layer == base ? tag : e.layer, locked || e.locked?]
        end
      end
      changes = {}
      skipped_conflicts = 0
      skipped_locked = 0
      contexts.each do |definition, uses|
        candidates = children.fetch(definition).select { |e| e.layer == base }
        next if candidates.empty?
        tags = uses.keys.map(&:first).uniq
        next if tags == [base]
        if tags.length != 1
          skipped_conflicts += candidates.length
          next
        end
        if uses.keys.any? { |_, locked| locked } || definition.instances.any?(&:locked?)
          skipped_locked += candidates.length
          next
        end
        candidates.each do |e|
          if e.locked?
            skipped_locked += 1
          else
            changes[e] = tags.first
          end
        end
      end
      {changes: changes, conflicts: skipped_conflicts, locked: skipped_locked,
       roots: roots.count { |e| e.layer == base }, definitions: contexts.length}
    end

    def run
      model = Sketchup.active_model
      if model.active_path
        UI.messagebox('Zakończ edycję grupy lub komponentu i uruchom TagTool ponownie.')
        return
      end
      result = plan(model)
      changes = result[:changes]
      report = ["TagTool – dziedziczenie tagów",
                "Grupy i komponenty do zmiany: #{changes.length}",
                "Sprawdzone definicje: #{result[:definitions]}",
                "Pominięte ze sprzecznymi tagami rodziców: #{result[:conflicts]}",
                "Pominięte z powodu blokad: #{result[:locked]}",
                "Nieoznakowane grupy główne bez rodzica: #{result[:roots]}"].join("\n")
      puts "[TagTool] #{report}"
      changes.values.tally.sort_by { |tag, n| [-n, tag.name] }.each do |tag,n|
        puts "[TagTool] #{tag.name}: #{n}"
      end
      if changes.empty?
        UI.messagebox(report + "\n\nNie ma jednoznacznych tagów do przypisania.")
        return
      end
      return unless UI.messagebox(report + "\n\nPrzypisać tagi w otwartym projekcie?\nIstniejące tagi i geometria pozostaną bez zmian. Cofnięcie: Ctrl+Z.", MB_YESNO) == IDYES
      base = model.layers[0]
      raise 'Model zmienił się po analizie. Uruchom narzędzie ponownie.' unless changes.all? { |e,tag| e.valid? && e.layer == base && !e.locked? && tag.valid? }
      raise 'Nie udało się rozpocząć operacji.' unless model.start_operation('TagTool – dziedziczenie tagów', true)
      begin
        changes.each { |e,tag| e.layer = tag }
        raise 'Nie wszystkie tagi zostały przypisane.' unless changes.all? { |e,tag| e.layer == tag }
        model.commit_operation
      rescue Exception
        model.abort_operation
        raise
      end
      model.active_view.invalidate
      UI.messagebox("Przypisano tagi: #{changes.length} grup i komponentów.\n\nZmiana w bieżącym projekcie. Ctrl+Z cofa całość. Zapis pliku pozostaje ręczny.")
    rescue StandardError => e
      puts "[TagTool] #{e.full_message}"
      UI.messagebox("TagTool: #{e.message}")
    end

    unless @registered
      UI.menu('Extensions').add_item('TagTool – dziedziczenie tagów') { Laprafal::DraftToolTagTool.run }
      @registered = true
    end
  end
end
