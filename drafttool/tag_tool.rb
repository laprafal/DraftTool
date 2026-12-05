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

    # Room identity is the top-level folder of an existing tag. Do not
    # infer from arbitrary geometry positions or tag-name fragments.
    def room_folder(tag)
      folder = tag.folder
      return nil unless folder
      folder = folder.folder while folder.folder
      folder
    end

    def helper_tag?(tag)
      tag.name == 'DO_UKRYCIA' || tag.get_attribute('DraftTool','room_hide_tag') == true
    end

    def candidate_tag?(tag,base)
      tag == base || (tag.name == 'DO_UKRYCIA' && tag.folder.nil?)
    end

    def folder_hide_plan(model)
      base = model.layers[0]
      roots = instances(model.entities).reject { |e| preview?(e) || e.get_attribute('DraftTool','line_test') }
      children = {}
      evidence = {}
      active = {}
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC)+30.0
      check = lambda do
        raise 'Limit analizy folderów. Model bez zmian.' if Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline || children.length > 10_000
      end
      # nil in evidence means an explicit non-folder tag: not enough
      # information to infer a room from that subtree alone.
      scan = lambda do |definition|
        return evidence[definition] if evidence.key?(definition)
        return {nil => true} if active[definition]
        check.call
        active[definition] = true
        nested = (children[definition] ||= instances(definition.entities))
        found = {}
        nested.each do |e|
          tag = e.layer
          unless tag == base || helper_tag?(tag)
            found[room_folder(tag)] = true
          end
          scan.call(e.definition).each_key { |folder| found[folder] = true }
        end
        active.delete(definition)
        evidence[definition] = found
      end
      roots.each { |e| scan.call(e.definition) }

      uses = {}
      seen = {}
      queue = roots.map { |e| [e,nil,false] }
      cursor = 0
      while cursor < queue.length
        check.call
        raise 'Limit wystąpień grup. Model bez zmian.' if cursor > 250_000
        e,parent_folder,locked = queue[cursor]
        cursor += 1
        locked ||= e.locked?
        tag = e.layer
        candidate = candidate_tag?(tag,base)
        found = evidence.fetch(e.definition)
        if candidate
          # With a known parent, accept only compatible evidence. Without
          # a parent, infer a room only from one unambiguous descendant folder.
          if parent_folder
            room = found.keys.any? { |f| f && f != parent_folder } ? nil : parent_folder
          else
            room = found.length == 1 ? found.keys.first : nil
          end
          (uses[e] ||= {})[[room,locked]] = true
        else
          room = room_folder(tag)
        end
        definition = e.definition
        locked ||= definition.instances.any?(&:locked?)
        key = [definition,room,locked]
        next if seen[key]
        seen[key] = true
        children.fetch(definition).each { |child| queue << [child,room,locked] }
      end
      changes = {}
      unknown = []
      blocked = 0
      uses.each do |e,contexts|
        if contexts.keys.any? { |_,locked| locked }
          blocked += 1
          next
        end
        folders = contexts.keys.map(&:first).uniq
        if folders.length == 1 && folders.first
          changes[e] = folders.first
        else
          unknown << e
        end
      end
      {changes: changes, unknown: unknown, blocked: blocked, definitions: children.length}
    end

    def room_hide_tag(model,folder)
      existing = model.layers.find { |tag| tag.folder == folder && tag.get_attribute('DraftTool','room_hide_tag') == true }
      return existing if existing
      stem = "DO_UKRYCIA – #{folder.name}"
      name = stem
      i = 2
      while (existing = model.layers[name])
        if existing.folder == folder
          existing.set_attribute('DraftTool','room_hide_tag',true)
          return existing
        end
        name = "#{stem} (#{i})"
        i += 1
      end
      tag = model.layers.add(name)
      folder.add_layer(tag)
      raise "Nie udało się dodać tagu do folderu #{folder.name}." unless tag.folder == folder
      tag.set_attribute('DraftTool','room_hide_tag',true)
      tag
    end

    def assign_untagged
      model = Sketchup.active_model
      if model.active_path
        UI.messagebox('Zakończ edycję grupy lub komponentu i uruchom TagTool ponownie.')
        return
      end
      result = folder_hide_plan(model)
      changes = result[:changes]
      totals = changes.values.tally
      report = ["TagTool – DO_UKRYCIA według folderów",
                "Grupy i komponenty do przypisania: #{changes.length}",
                "Foldery: #{totals.length}",
                "Bez jednoznacznego folderu: #{result[:unknown].length}",
                "Pominięte z powodu blokad: #{result[:blocked]}"].join("\n")
      puts "[TagTool] #{report}"
      totals.sort_by { |folder,n| folder.name }.each { |folder,n| puts "[TagTool] #{folder.name}: #{n}" }
      result[:unknown].first(100).each do |e|
        puts "[TagTool] BEZ FOLDERU | #{e.name.to_s.empty? ? e.definition.name : e.name} | PID #{e.persistent_id} | #{e.layer.name}"
      end
      if changes.empty?
        UI.messagebox(report + "\n\nNie ma jednoznacznych przypisań. Pozostałe grupy bez zmian.")
        return
      end
      return unless UI.messagebox(report + "\n\nUtworzyć osobne tagi w folderach i przenieść grupy?\nStary DO_UKRYCIA pozostanie dla nierozpoznanych grup. Nowe tagi mogą zmienić widoczność w scenach. Ctrl+Z cofa całość.",MB_YESNO) == IDYES
      base = model.layers[0]
      raise 'Model zmienił się po analizie.' unless changes.all? { |e,folder| e.valid? && candidate_tag?(e.layer,base) && !e.locked? && folder.valid? }
      raise 'Nie udało się rozpocząć operacji.' unless model.start_operation('TagTool – DO_UKRYCIA według folderów',true)
      begin
        targets = totals.keys.to_h { |folder| [folder,room_hide_tag(model,folder)] }
        changes.each { |e,folder| e.layer = targets.fetch(folder) }
        raise 'Nie wszystkie tagi zostały przypisane.' unless changes.all? { |e,folder| e.layer == targets.fetch(folder) }
        model.commit_operation
      rescue Exception
        model.abort_operation
        raise
      end
      model.active_view.invalidate
      UI.messagebox(report + "\n\nGotowe. Steruj tagami DO_UKRYCIA w poszczególnych folderach. Nierozpoznane grupy pozostawiono bez zmian.")
    rescue StandardError => e
      puts "[TagTool] #{e.full_message}"
      UI.messagebox("TagTool: #{e.message}")
    end
  end
end
