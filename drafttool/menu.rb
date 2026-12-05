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
      return if @registered
      menu = UI.menu('Extensions').add_submenu('DraftTool')
      menu.add_item('Generuj rzut wektorowy') { execute(:run_vector) }
      menu.add_item('Przekrój i kreskowanie') { execute(:run_section) }
      menu.add_separator
      tools = menu.add_submenu('Narzędzia pomocnicze')
      tools.add_item('Diagnostyka ciężkich komponentów') { Laprafal::DraftToolDiagnostics.run }
      tools.add_item('Dziedziczenie tagów po rodzicu') { Laprafal::DraftToolTagTool.run }
      tools.add_item('DO_UKRYCIA według folderów') { Laprafal::DraftToolTagTool.assign_untagged }
      @registered = true
    end
  end
end
