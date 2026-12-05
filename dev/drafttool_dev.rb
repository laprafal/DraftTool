# frozen_string_literal: true
require 'sketchup.rb'
require 'tmpdir'
require 'cgi'

module Laprafal
  module DraftToolDev
    extend self
    ROOT = File.read(File.join(__dir__, 'drafttool_dev_path.txt'), encoding: 'UTF-8').strip unless const_defined?(:ROOT, false)
    RUNTIME = File.join(ROOT, 'drafttool', 'runtime.rb') unless const_defined?(:RUNTIME, false)
    @log ||= []

    def log(message)
      entry = "#{Time.now.strftime('%H:%M:%S')} #{message}"
      @log << entry
      @log.shift while @log.length > 200
      puts "[DraftTool] #{entry}"
    end

    # Git for Windows Bash writes stdout/stderr to files rather than
    # relying on pipes from the embedded SketchUp Ruby process.
    def git(*args)
      bash_config = File.join(__dir__, 'drafttool_dev_bash.txt')
      raise 'Git Bash path not configured. Run install-dev.sh in Git Bash.' unless File.file?(bash_config)
      bash = File.read(bash_config, encoding: 'UTF-8').strip
      raise "Git Bash not found: #{bash}" unless File.file?(bash)
      script = <<~'SH'
        #!/usr/bin/env bash
        export PATH="/mingw64/bin:/mingw32/bin:/clangarm64/bin:/usr/bin:$PATH"
        root=$(cygpath -u "$DRAFTTOOL_GIT_ROOT") || exit 125
        out=$(cygpath -u "$DRAFTTOOL_GIT_OUT") || exit 125
        err=$(cygpath -u "$DRAFTTOOL_GIT_ERR") || exit 125
        code=$(cygpath -u "$DRAFTTOOL_GIT_CODE") || exit 125
        git -C "$root" -c http.lowSpeedLimit=1000 -c http.lowSpeedTime=15 "$@" >"$out" 2>"$err"
        result=$?
        printf '%s\n' "$result" >"$code"
        exit "$result"
      SH
      Dir.mktmpdir('drafttool-git-') do |dir|
        runner = File.join(dir, 'git-run.sh')
        out = File.join(dir, 'stdout.txt')
        err = File.join(dir, 'stderr.txt')
        code = File.join(dir, 'exit.txt')
        File.binwrite(runner, script)
        env = {
          'GIT_TERMINAL_PROMPT' => '0',
          'DRAFTTOOL_GIT_ROOT' => File.expand_path(ROOT),
          'DRAFTTOOL_GIT_OUT' => out,
          'DRAFTTOOL_GIT_ERR' => err,
          'DRAFTTOOL_GIT_CODE' => code
        }
        ok = system(env, bash, '--noprofile', '--norc', runner, *args)
        output = File.file?(out) ? File.binread(out).force_encoding('UTF-8').scrub.strip : ''
        error = File.file?(err) ? File.binread(err).force_encoding('UTF-8').scrub.strip : ''
        exit_code = File.file?(code) ? File.read(code).strip : 'missing'
        unless ok && exit_code == '0'
          raise "Git #{args.first} failed (exit #{exit_code}): #{error}\n#{output}"
        end
        if args.first == 'rev-parse' && output.empty?
          raise 'Git returned no commit identifier'
        end
        output
      end
    end

    def reload_runtime
      # Evaluate in a fresh namespace; keep previous runtime if loading fails.
      candidate = Module.new
      candidate.module_eval(File.read(RUNTIME, encoding: 'UTF-8'), RUNTIME, 1)
      raise 'Missing runtime entry points' unless candidate.respond_to?(:version) && candidate.respond_to?(:smoke_test)
      @runtime = candidate
      @loaded_commit = begin
        git('rev-parse', '--short', 'HEAD')
      rescue StandardError
        'unknown'
      end
      log("Loaded #{@runtime.version} / #{@loaded_commit}")
      true
    rescue StandardError, ScriptError => e
      log(e.full_message)
      false
    end

    def reload_local
      UI.messagebox(reload_runtime ? "DraftTool: #{@runtime.version} loaded." : 'Reload failed. See Diagnostics.')
    end

    def update
      branch = git('branch', '--show-current')
      raise "Expected develop, got #{branch.inspect}. Check Diagnostics." unless branch == 'develop'
      raise 'Local changes detected. Commit or stash them first.' unless git('status', '--porcelain').empty?
      log(git('pull', '--ff-only', 'origin', 'develop'))
      if reload_runtime
        UI.messagebox("DraftTool updated: #{@runtime.version} / #{@loaded_commit}")
      else
        UI.messagebox('Update downloaded, but reload failed. Previous loaded code was retained. See Diagnostics.')
      end
    rescue StandardError, ScriptError => e
      log(e.full_message)
      UI.messagebox('DraftTool update failed. See Diagnostics.')
    end

    def smoke_test
      raise 'No runtime loaded' unless @runtime
      result = @runtime.smoke_test
      log(result)
      UI.messagebox(result)
    rescue StandardError, ScriptError => e
      log(e.full_message)
      UI.messagebox('Test failed. See Diagnostics.')
    end

    def diagnostics
      if @dialog && @dialog.visible?
        @dialog.close
      end
      @dialog = UI::HtmlDialog.new(dialog_title: 'DraftTool diagnostics', width: 650, height: 440, resizable: true)
      info = ["SketchUp: #{Sketchup.version}", "Ruby: #{RUBY_VERSION}",
              "Repository: #{ROOT}", "Loaded commit: #{@loaded_commit}",
              "Runtime: #{@runtime&.version}", '', *@log].join("\n")
      @dialog.set_html(<<~HTML)
        <!doctype html><meta charset="UTF-8">
        <style>body{font:14px system-ui;margin:16px}textarea{width:100%;height:300px;box-sizing:border-box;font:12px monospace}button{padding:8px;margin-bottom:8px}</style>
        <button onclick="const t=document.getElementById('log');t.select();document.execCommand('copy')">Copy diagnostics</button>
        <textarea id="log" readonly>#{CGI.escapeHTML(info)}</textarea>
      HTML
      @dialog.show
    end

    unless file_loaded?(__FILE__)
      menu = UI.menu('Extensions').add_submenu('DraftTool DEV')
      menu.add_item('Update from GitHub + Reload') { update }
      menu.add_item('Reload local code') { reload_local }
      menu.add_item('Smoke test') { smoke_test }
      menu.add_item('Diagnostics') { diagnostics }
      file_loaded(__FILE__)
      reload_runtime
    end
  end
end
