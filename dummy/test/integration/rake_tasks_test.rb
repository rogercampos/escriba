require "test_helper"
require "rake"
require "fileutils"
require "tmpdir"

# The tasks the gem's Railtie adds, run against this app's own source and
# config/locales/escriba.*.yml.
class RakeTasksTest < ActiveSupport::TestCase
  setup do
    Rails.application.load_tasks if Rake::Task.tasks.empty?
  end

  def run_task(name)
    task = Rake::Task[name]
    task.reenable
    capture_io { task.invoke }
  end

  # Runs the block with Rails.root pointing at a copy of this app's source and
  # catalog, so a test can change both without touching the committed files.
  def in_app_copy
    original_root = Rails.application.config.root
    Dir.mktmpdir do |dir|
      root = Pathname.new(dir).realpath
      FileUtils.cp_r(original_root.join("app"), root)
      FileUtils.mkdir_p(root.join("config"))
      FileUtils.cp_r(original_root.join("config/locales"), root.join("config"))
      Rails.application.config.root = root
      yield root
    ensure
      Rails.application.config.root = original_root
    end
  end

  # escriba:check aborts (exit status 1, what fails an app's CI) with the
  # problems as its message, which Ruby prints on stderr.
  def assert_check_fails
    error = assert_raises(SystemExit) { run_task("escriba:check") }

    assert_equal 1, error.status
    assert_match(/\Aescriba:check FAILED:\n/, error.message)
    error.message
  end

  test "escriba:check passes on the committed catalog" do
    out, = run_task("escriba:check")

    assert_match(/\Aescriba:check OK: 10 strings, 13 untranslated entry\(ies\) across 3 locale\(s\)\./, out)
  end

  test "escriba:stats reports what is translated per locale" do
    out, = run_task("escriba:stats")

    assert_match(/es +10 \/ 10 +100\.0%/, out)
    assert_match(/fr +3 \/ 10 +30\.0%/, out)
  end

  test "a new string fails escriba:check until escriba:dump_yml adds it, keeping every translation" do
    in_app_copy do |root|
      root.join("app/views/demo/archive.html.erb").write(%(<p><%= E18n.t("Archive") %></p>\n))

      problems = assert_check_fails
      %w[es fr it].each do |locale|
        assert_includes problems,
          "  - config/locales/escriba.#{locale}.yml is out of date (1 new string(s) without an entry): run bin/rails escriba:dump_yml"
      end

      out, = run_task("escriba:dump_yml")

      assert_equal(%w[es fr it].map { |locale| "#{root}/config/locales/escriba.#{locale}.yml" },
        out.lines(chomp: true).sort)
      fr = root.join("config/locales/escriba.fr.yml").read
      assert_match(/^    # Archive\n    \h{16}: ''$/, fr)
      assert_match(/^    # meaning: to store\n    0a5a78301d2e3603: Enregistrer$/, fr)

      out, = run_task("escriba:check")
      assert_match(/\Aescriba:check OK: 11 strings, 16 untranslated entry\(ies\) across 3 locale\(s\)\./, out)
    end
  end

  test "dynamic calls are warned about by escriba:dump_yml, listed by escriba:stats and fail escriba:check" do
    in_app_copy do |root|
      root.join("app/helpers/labels_helper.rb").write(<<~RUBY)
        module LabelsHelper
          def label_for(copy)
            E18n.t(copy)
          end
        end
      RUBY

      _, err = run_task("escriba:dump_yml")
      assert_includes err, "escriba: skipped dynamic E18n.t call at #{root}/app/helpers/labels_helper.rb:3 " \
                           "(copy not statically derivable)\n"

      out, = run_task("escriba:stats")
      rule = "-" * 72
      assert_includes out, "Dynamic calls — cannot be analyzed (1)\n#{rule}\n  #{root}/app/helpers/labels_helper.rb:3\n"

      problems = assert_check_fails
      assert_includes problems, "  - Dynamic E18n.t call (pass string literals as copy and meaning, or it can't be " \
                                "translated): app/helpers/labels_helper.rb:3\n"
    end
  end

  test "a source file that does not parse stops escriba:dump_yml, is listed by escriba:stats and fails escriba:check" do
    in_app_copy do |root|
      root.join("app/views/demo/archive.html.erb").write(%(<p><%= E18n.t("Archive") %></p>\n))
      root.join("app/views/demo/broken.html.erb").write(%(<% if x %><%= E18n.t("Lost") %>\n))
      files = -> { root.glob("config/locales/*.yml").to_h { |file| [file.basename.to_s, file.read] } }
      before = files.call

      error = assert_raises(SystemExit) { run_task("escriba:dump_yml") }

      assert_equal 1, error.status
      assert_match(/\Aescriba:dump_yml wrote nothing: /, error.message)
      assert_includes error.message, "  - #{root}/app/views/demo/broken.html.erb: line "
      assert_equal before, files.call

      out, = run_task("escriba:stats")
      rule = "-" * 72
      assert_includes out, "Files that could not be parsed (1)\n#{rule}\n  #{root}/app/views/demo/broken.html.erb: line "

      problems = assert_check_fails
      assert_includes problems, "  - Could not parse app/views/demo/broken.html.erb: line "
    end
  end

  test "escriba:dump_yml writes no file at all when one of them cannot be read" do
    in_app_copy do |root|
      root.join("app/views/demo/archive.html.erb").write(%(<p><%= E18n.t("Archive") %></p>\n))
      # The last one in order, and one the dump would delete
      root.join("config/locales/escriba.it.yml").write("it:\n  escriba: [\n")
      root.join("config/locales/escriba.de.yml").write("de:\n  escriba: {}\n")
      files = -> { root.glob("config/locales/*.yml").to_h { |file| [file.basename.to_s, file.read] } }
      before = files.call

      error = assert_raises(Escriba::InvalidDumpFile) { run_task("escriba:dump_yml") }

      assert_match(%r{\A#{root}/config/locales/escriba\.it\.yml: }, error.message)
      assert_equal before, files.call
    end
  end

  test "escriba:dump_yml loses no translation of a source file that does not parse for now" do
    in_app_copy do |root|
      view = root.join("app/views/demo/show.html.erb")
      source = view.read
      spanish = root.join("config/locales/escriba.es.yml")
      translations = YAML.safe_load(spanish.read)

      view.write("#{source}<% if x %>\n")
      assert_raises(SystemExit) { run_task("escriba:dump_yml") }
      view.write(source)
      run_task("escriba:dump_yml")

      assert_equal translations, YAML.safe_load(spanish.read)
    end
  end
end
