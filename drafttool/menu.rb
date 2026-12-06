# frozen_string_literal: true
module Laprafal
  module DraftToolMenu
    extend self

    def execute(method)
      result = @runtime.public_send(method)
      UI.messagebox(result.to_s) unless result == 'Anulowano.'
    rescue StandardError, ScriptError => e
      puts "[DraftTool] #{e.full_message}"
      UI.messagebox("DraftTool: #{e.message}")
    end

    def register(runtime)
      @runtime = runtime
      if @registered
        unless @optimize_2d_registered
          UI.menu('Extensions').add_item('DraftTool – Optymalizacja 2D') { execute(:optimize_2d) }
          @optimize_2d_registered = true
        end
        unless @publish_registered
          # A legacy menu has no saved handle. Keep publishing available
          # immediately; after restart it is inside the DraftTool submenu.
          UI.menu('Extensions').add_item('DraftTool – Publikuj dokumentację') { execute(:run_publish) }
          @publish_registered = true
        end
        return
      end
      menu = UI.menu('Extensions').add_submenu('DraftTool')
      menu.add_item('Generuj rzut wektorowy') { execute(:run_vector) }
      menu.add_item('Przekrój techniczny') { execute(:run_section) }
      menu.add_item('Publikuj dokumentację') { execute(:run_publish) }
      menu.add_item('Optymalizacja 2D') { execute(:optimize_2d) }
      @optimize_2d_registered = true
      @publish_registered = true
      menu.add_separator
      tools = menu.add_submenu('Narzędzia pomocnicze')
      tools.add_item('Diagnostyka ciężkich komponentów') { Laprafal::DraftToolDiagnostics.run }
      tools.add_item('Dziedziczenie tagów po rodzicu') { Laprafal::DraftToolTagTool.run }
      tools.add_item('DO_UKRYCIA według folderów') { Laprafal::DraftToolTagTool.assign_untagged }
      @registered = true
    end
  end
end
