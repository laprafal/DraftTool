# frozen_string_literal: true

# Publish just the documentation definition, never a copy of the full
# project. The main SKP remains the editable source of truth.
def self.publish_documentation(model=Sketchup.active_model)
  require 'tmpdir'
  require 'fileutils'
  raise 'Zakończ edycję grupy przed publikacją.' if model.active_path
  group = documentation_group(model)
  raise 'Najpierw wygeneruj rzut techniczny.' unless group && group.valid?
  source = model.path.to_s
  raise 'Zapisz najpierw główny projekt SKP, następnie opublikuj dokumentację.' if source.empty?
  dir = File.dirname(source)
  stem = File.basename(source,File.extname(source))
  target = File.join(dir,"#{stem}-Dokumentacja.skp")
  raise 'Nie można nadpisać projektu źródłowego.' if File.expand_path(target).casecmp?(File.expand_path(source))
  previous = group.get_attribute('DraftTool','published_path')
  if File.exist?(target) && (!previous || !File.expand_path(previous).casecmp?(File.expand_path(target)))
    answer = UI.messagebox("Plik już istnieje:\n#{target}\n\nCzy ma być automatycznie aktualizowany przez DraftTool? Nie edytuj go ręcznie — jest plikiem wynikowym.", MB_YESNO)
    return 'Publikacja anulowana. Istniejący plik bez zmian.' unless answer == IDYES
  end
  # The staged file is on the same volume. Never delete the previous
  # publication before a new, nonempty SKP has been saved successfully.
  Dir.mktmpdir('drafttool-publish-',dir) do |tmp|
    staged = File.join(tmp,'document.skp')
    raise 'Nie udało się zapisać definicji dokumentacji.' unless group.definition.save_copy(staged)
    raise 'Wynikowy SKP jest pusty.' unless File.file?(staged) && File.size(staged)>0
    File.rename(staged,target)
  end
  bytes = File.size(target)
  # Persist path only after successful replacement; do not auto-save
  # the source project (the user may have unrelated unsaved edits).
  unless previous == target
    if model.start_operation('DraftTool – zapamiętanie publikacji',true)
      begin
        group.set_attribute('DraftTool','published_path',target)
        model.commit_operation
      rescue StandardError
        model.abort_operation
        raise
      end
    end
  end
  msg = "Dokumentacja SKP: #{(bytes/1024.0/1024.0).round(2)} MB\n#{target}\nZaktualizuj odniesienie w LayOut."
  Laprafal::DraftToolDiagnostics.write("PUBLIKACJA | #{bytes} B | #{target}")
  msg
rescue StandardError => e
  Laprafal::DraftToolDiagnostics.write("PUBLIKACJA BŁĄD | #{e.full_message}")
  "Rzut w projekcie pozostaje bez zmian. Nie potwierdzono publikacji SKP: #{e.message}"
end

def self.run_publish
  publish_documentation
end
