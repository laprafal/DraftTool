# frozen_string_literal: true
def self.version
  '0.0.1-dev'
end

def self.smoke_test
  model = Sketchup.active_model
  "DraftTool #{version} OK\nSketchUp #{Sketchup.version}\nActive model: #{model.title}\nRoot entities: #{model.entities.length}"
end
