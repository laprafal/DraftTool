# frozen_string_literal: true
require 'sketchup.rb'
require 'fileutils'

module Laprafal
  module DraftToolDiagnostics
    extend self

    def log_path
      base = ENV['LOCALAPPDATA'] || Dir.home
      File.join(base, 'DraftTool', 'logs', 'diagnostyka.log')
    end

    def show_console
      SKETCHUP_CONSOLE.show
    rescue StandardError
      # Logging still works if the console cannot be opened automatically.
    end

    def write(message, console: true)
      timestamp = Time.now.strftime('%H:%M:%S.%L')
      puts "[DraftTool #{timestamp}] #{message}" if console && !message.start_with?('AUDYT START', 'AUDYT OK', 'PRZEKRÓJ START', 'PRZEKRÓJ OK')
      path = log_path
      FileUtils.mkdir_p(File.dirname(path))
      # Keep the last run after a crash, but bound long-term disk usage.
      if File.exist?(path) && File.size(path) > 5_000_000
        File.rename(path, path + '.old') unless File.exist?(path + '.old')
        File.delete(path) if File.exist?(path)
      end
      File.open(path, 'a:UTF-8') do |f|
        f.puts("#{Time.now.strftime('%Y-%m-%d %H:%M:%S.%L')} | #{message}")
        f.flush
      end
    rescue StandardError => e
      puts "[DraftTool] Nie można zapisać logu: #{e.message}"
    end

    def instance?(e)
      e.is_a?(Sketchup::Group) || e.is_a?(Sketchup::ComponentInstance)
    end

    def description(e)
      name = e.name.to_s.strip
      name = e.definition.name.to_s.strip if name.empty?
      name = e.typename if name.empty?
      "#{name.gsub(/[\r\n]/,' ')} [PID #{e.persistent_id}; tag #{e.layer.name}]"
    end

    def start(model, mode)
      show_console
      write("===== NOWA SESJA | #{mode} | #{model.title} | SketchUp #{Sketchup.version} =====")
    end

    # Count definitions once, but count their repeated instances in expanded
    # totals. Nested visibility is deliberately not subtracted: upper bound.
    def definition_cost(definition, memo, active, context, state)
      return memo[definition] if memo.key?(definition)
      return [0,0] if active[definition]
      raise 'Limit czasu audytu' if Process.clock_gettime(Process::CLOCK_MONOTONIC) > state[:deadline]
      raise 'Limit definicji audytu' if memo.length + active.length >= 2000
      active[definition] = true
      state[:current] = context
      ents = definition.entities
      faces = ents.grep(Sketchup::Face).length
      edges = ents.grep(Sketchup::Edge).length
      own = [faces,edges]
      children = ents.grep(Sketchup::Group) + ents.grep(Sketchup::ComponentInstance)
      children.each do |e|
        child = definition_cost(e.definition,memo,active,context + ' > ' + description(e),state)
        faces += child[0]
        edges += child[1]
      end
      memo[definition] = [faces,edges]
      state[:definitions] << [faces,edges,own[0],own[1],context]
      state[:current] = context
      memo[definition]
    ensure
      active.delete(definition)
    end

    def audit(model, structured: false)
      memo, active, rows = {}, {}, []
      state = {deadline: Process.clock_gettime(Process::CLOCK_MONOTONIC)+15.0, definitions: []}
      failure = nil
      objects = []
      begin
        model.entities.each do |e|
          next unless instance?(e)
          next if e.get_attribute('DraftTool','section_preview') || e.get_attribute('DraftTool','line_test')
          next if e.hidden? || !model.drawing_element_visible?([e])
          desc = description(e)
          write("AUDYT START #{desc}", console: false)
          faces,edges = definition_cost(e.definition,memo,active,desc,state)
          rows << [faces,edges,desc]
          objects << {entity: e, faces: faces, edges: edges, name: desc}
          write("AUDYT OK #{desc} | #{faces} pow. | #{edges} kraw.", console: false)
        end
      rescue StandardError => e
        failure = e.message
        write("AUDYT PRZERWANY: #{failure} | #{state[:current]}")
        write(e.full_message, console: false)
      end
      ranked = rows.sort_by { |f,edges,_| -(f+edges) }
      detail = ranked.first(30).each_with_index.map { |(f,e,n),i| "#{i+1}. #{n} | #{f} powierzchni | #{e} krawędzi" }
      nested = state[:definitions].sort_by { |f,e,_,_,_| -(f+e) }.first(20).map do |f,e,own_f,own_e,n|
        "#{n} | łącznie #{f} pow. / #{e} kraw.; własne #{own_f} pow. / #{own_e} kraw."
      end
      report = ["Ranking widocznych grup i komponentów głównych (do 30):", *detail,
        "Najcięższe definicje, również zagnieżdżone (do 20):", *nested,
        "Policzone obiekty główne: #{rows.length}; definicje: #{memo.length}",
        "Liczby obejmują również ukrytą geometrię wewnątrz definicji; to szacunek górny, nie dowód przyczyny awarii.",
        (failure ? "Wynik częściowy: #{failure}" : "Audyt zakończony." )].join("\n")
      write(report, console: false)
      top = ranked.first(10).each_with_index.map { |(f,e,n),i| "#{i+1}. #{n} | #{f} pow. | #{e} kraw." }
      puts "[DraftTool] TOP 10 – #{rows.length} obiektów, #{memo.length} definicji (również ukryta geometria wewnętrzna)"
      puts top
      puts "[DraftTool] Wynik częściowy: #{failure}" if failure
      structured ? {objects: objects, failure: failure, report: report} : report
    end

    def run
      model = Sketchup.active_model
      start(model,'Samodzielny audyt')
      report = audit(model)
      Sketchup.status_text = "DraftTool: diagnostyka zakończona – raport w konsoli Ruby."
    end

    unless @registered
      UI.menu('Extensions').add_item('DraftTool – diagnostyka ciężkich komponentów') { Laprafal::DraftToolDiagnostics.run }
      @registered = true
    end
  end
end
