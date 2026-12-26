# frozen_string_literal: true

require "test_helper"
require "tmpdir"
require "fileutils"

class TestConfiguration < Minitest::Test
  def setup
    Escriba.reset_config!
  end

  def teardown
    Escriba.reset_config!
  end

  def test_default_dev_locale_is_en
    assert_equal :en, Escriba.config.dev_locale
  end

  def test_available_locales_default_to_i18n
    assert_equal I18n.available_locales, Escriba.config.available_locales
  end

  def test_translated_locales_are_the_available_ones_but_the_dev_locale
    Escriba.configure { |c| c.available_locales = %w[en es fr] }

    assert_equal %i[es fr], Escriba.translated_locales
  end

  def in_app(*dirs)
    Dir.mktmpdir do |dir|
      root = File.realpath(dir)
      dirs.each do |name|
        FileUtils.mkdir_p(File.join(root, name))
        File.write(File.join(root, name, "copy.rb"), %(E18n.t("From #{name}")))
      end
      Dir.chdir(root) { yield root }
    end
  end

  def test_the_source_is_app_and_lib_by_default_whichever_exist
    in_app("app", "config") { assert_equal ["From app"], Escriba.source_extractor.strings.map(&:source_copy) }
    in_app("app", "lib") { assert_equal ["From app", "From lib"], Escriba.source_extractor.strings.map(&:source_copy) }
  end

  def test_source_paths_can_be_other_directories_and_single_files
    in_app("app", "config", "engines/blog") do |root|
      Escriba.config.source_paths = ["app", "app/copy.rb", "config/copy.rb", File.join(root, "engines")]

      assert_equal ["From app", "From config", "From engines/blog"],
        Escriba.source_extractor.strings.map(&:source_copy)
    end
  end

  def test_a_configured_source_path_must_exist
    in_app("app") do |root|
      Escriba.config.source_paths = %w[app engines]

      error = assert_raises(Escriba::Error) { Escriba.source_extractor }
      assert_equal "config.source_paths has paths that don't exist: #{root}/engines", error.message
    end
  end

  def test_reset_config_restores_defaults
    Escriba.configure { |c| c.dev_locale = :de }
    Escriba.reset_config!

    assert_equal :en, Escriba.config.dev_locale
  end
end
