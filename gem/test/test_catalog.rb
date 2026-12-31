# frozen_string_literal: true

require "test_helper"
require "tmpdir"

class TestCatalog < Minitest::Test
  def setup
    Escriba.reset_config!
    Escriba.config.available_locales = %i[en es fr]
    @dir = Dir.mktmpdir
  end

  def teardown
    FileUtils.remove_entry(@dir)
    Escriba.reset_config!
    I18n.backend.reload!
  end

  def string(copy)
    plural = copy.is_a?(Hash)
    Escriba::SourceExtractor::ExtractedString.new(key: copy.to_s, source_copy: copy, plural: plural)
  end

  def translated?(copy, value, **options)
    Escriba::Catalog.translated?(string(copy), value, **options)
  end

  def test_a_singular_is_translated_when_it_has_text
    assert_equal [true, false, false, false, false],
      ["Guardar", "", "  ", nil, 123].map { |value| translated?("Save", value) }
  end

  def test_a_plural_is_translated_when_every_form_its_locale_uses_has_text
    copy = { "one" => "1 page", "other" => "%{count} pages" }

    assert translated?(copy, { "one" => "1 página", "other" => "%{count} páginas" })
    refute translated?(copy, { "one" => "", "other" => "%{count} páginas" })
    refute translated?(copy, { "one" => "1 página", "other" => "" })
    refute translated?(copy, "%{count} páginas")
    # Polish needs forms the source doesn't have; Japanese lacks one it has.
    refute translated?(copy, { "one" => "1 strona", "other" => "%{count} strony" }, plural_forms: %w[one few many other])
    assert translated?(copy, { "one" => "", "other" => "%{count}ページ" }, plural_forms: %w[other])
  end

  # I18n shows "zero" for a count of 0 in every locale that has it, whether or
  # not the locale's own rule uses that form.
  def test_a_plural_with_a_zero_form_in_the_source_needs_it_in_every_locale
    copy = { "zero" => "No files yet", "one" => "%{count} file", "other" => "%{count} files" }
    value = { "zero" => "", "one" => "%{count} archivo", "other" => "%{count} archivos" }

    refute translated?(copy, value, plural_forms: %w[one other])
    refute translated?(copy, value.except("zero"), plural_forms: %w[one other])
    assert translated?(copy, value.merge("zero" => "Aún no hay archivos"), plural_forms: %w[one other])
    # Without a text in the source there is nothing to translate.
    assert translated?(copy.except("zero"), value, plural_forms: %w[one other])
    assert translated?(copy.merge("zero" => ""), value, plural_forms: %w[one other])
  end

  def test_untranslated_and_coverage_read_each_locale_file
    save, delete = string("Save"), string("Delete")
    File.write(File.join(@dir, "escriba.es.yml"), YAML.dump("es" => { "escriba" => { "Save" => "Guardar" } }))
    catalog = Escriba::Catalog.new(dir: @dir, strings: [save, delete])

    assert_equal [delete], catalog.untranslated(:es)
    assert_equal [save, delete], catalog.untranslated(:fr)
    assert_equal({ es: [1, 2], fr: [0, 2] }, catalog.coverage)
  end
end
