# frozen_string_literal: true

require "test_helper"
require "tmpdir"

class TestStats < Minitest::Test
  def setup
    Escriba.reset_config!
    Escriba.config.available_locales = %i[en es]
  end

  def teardown
    Escriba.reset_config!
  end

  def report(code, **options)
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "page.rb"), code)
      extractor = Escriba::SourceExtractor.new(paths: [dir])
      catalog = Escriba::Catalog.new(dir: dir, strings: extractor.strings)
      return Escriba::Stats.new(extractor: extractor, catalog: catalog, **options).to_s
    end
  end

  def test_ranks_the_most_used_copies
    text = report(<<~RUBY, top: 2)
      E18n.t("Save")
      E18n.t("Delete"); E18n.t("Delete"); E18n.t("Delete")
      E18n.t(one: "1 item", other: "%{count} items", count: 1); E18n.t(one: "1 item", other: "%{count} items", count: 2)
    RUBY

    assert_includes text, "Most-used copies (top 2)\n#{"-" * 72}\n     3×  Delete\n     2×  %{count} items (plural)\n\n"
    assert_match(/^  Total call sites \(usages\)     : 6$/, text)
    assert_match(/^  es +0 \/ 3 +0\.0%$/, text)
  end

  def test_lists_copies_sharing_their_text_under_different_meanings
    text = report(%(E18n.t("Save", meaning: "to store")\nE18n.t("Save")\nE18n.t("Delete")))

    assert_includes text, "Copies sharing source text under different meanings (1)\n#{"-" * 72}\n  Save\n" \
                          "      meaning: \"to store\"\n      meaning: nil\n"
  end

  def test_shortens_long_copies_to_one_line
    text = report(%(E18n.t("#{"long  copy " * 10}", meaning: "x")))

    assert_includes text, "\n  #{("long copy " * 10)[0, 67]}...\n"
  end

  def test_an_app_without_strings_has_a_report
    assert_includes report(""), "  (no copy is used more than once)\n"
  end
end
