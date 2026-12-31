# frozen_string_literal: true

require "test_helper"
require "tmpdir"

class TestE18n < Minitest::Test
  def setup
    Escriba.reset_config!
    I18n.locale = :en
  end

  def teardown
    I18n.backend.reload!
    I18n.locale = :en
  end

  # What a config/locales/escriba.<locale>.yml file holds, once I18n loads it.
  def store_yml(locale, hash_key, value)
    I18n.backend.store_translations(locale, escriba: { hash_key => value })
  end

  # ---------------- Signature errors ----------------

  def test_singular_requires_a_string
    assert_raises(Escriba::ArgumentError) { E18n.t }
    assert_raises(Escriba::ArgumentError) { E18n.t(42) }
  end

  def test_singular_rejects_multiple_positional_args
    assert_raises(Escriba::ArgumentError) { E18n.t("a", "b") }
  end

  def test_plural_requires_count
    assert_raises(Escriba::ArgumentError) do
      E18n.t(one: "1 item", other: "%{count} items")
    end
  end

  def test_plural_requires_other_form
    assert_raises(Escriba::ArgumentError) do
      E18n.t(one: "1 item", count: 1)
    end
  end

  def test_plural_rejects_a_form_that_is_not_a_string
    error = assert_raises(Escriba::ArgumentError) do
      E18n.t(one: "1 item", other: 5, count: 1)
    end
    assert_equal "Plural form values must be Strings", error.message
  end

  def test_plural_rejects_positional_arg
    assert_raises(Escriba::ArgumentError) do
      E18n.t("a copy", one: "1", other: "%{count}", count: 1)
    end
  end

  # ---------------- Dev locale: the copy in the code ----------------

  def test_dev_locale_returns_the_source_copy
    assert_equal "Save", E18n.t("Save")
  end

  def test_dev_locale_interpolates
    assert_equal "Hello Roger", E18n.t("Hello %{name}", name: "Roger")
  end

  def test_dev_locale_pluralizes
    assert_equal "1 item", E18n.t(one: "1 item", other: "%{count} items", count: 1)
    assert_equal "5 items", E18n.t(one: "1 item", other: "%{count} items", count: 5)
  end

  def test_a_source_with_only_an_other_form_shows_it_for_every_count
    assert_equal ["0 sheep", "1 sheep", "2 sheep"], [0, 1, 2].map { |n| E18n.t(other: "%{count} sheep", count: n) }
  end

  def test_dev_locale_ignores_a_value_stored_for_it
    store_yml(:en, Escriba::KeyDeriver.for_singular("Save"), "Save (edited)")

    assert_equal "Save", E18n.t("Save")
  end

  # ---------------- Other locales: their YAML file ----------------

  def test_serves_the_translation_from_the_file
    store_yml(:es, Escriba::KeyDeriver.for_singular("Save"), "Guardar")

    I18n.locale = :es
    assert_equal "Guardar", E18n.t("Save")
  end

  def test_reads_escriba_files_from_the_i18n_load_path
    Dir.mktmpdir do |dir|
      path = File.join(dir, "escriba.es.yml")
      File.write(path, YAML.dump("es" => { "escriba" => { Escriba::KeyDeriver.for_singular("Delete") => "Borrar" } }))
      I18n.load_path += [path]
      I18n.backend.reload!

      I18n.locale = :es
      assert_equal "Borrar", E18n.t("Delete")
    ensure
      I18n.load_path -= [path]
    end
  end

  def test_interpolates_the_translation
    store_yml(:es, Escriba::KeyDeriver.for_singular("Hello %{name}"), "Hola %{name}")

    I18n.locale = :es
    assert_equal "Hola Roger", E18n.t("Hello %{name}", name: "Roger")
  end

  def test_pluralizes_the_translation
    store_yml(:es, Escriba::KeyDeriver.for_plural(one: "1 item", other: "%{count} items"),
      { one: "1 elemento", other: "%{count} elementos" })

    I18n.locale = :es
    assert_equal "1 elemento", E18n.t(one: "1 item", other: "%{count} items", count: 1)
    assert_equal "5 elementos", E18n.t(one: "1 item", other: "%{count} items", count: 5)
  end

  # Polish's plural rule, as rails-i18n declares it, cut down to whole numbers.
  # In a backend of its own, which caches each locale's rule.
  def with_polish
    backend, locales = I18n.backend, I18n.available_locales
    I18n.backend = Escriba::Backend.new
    I18n.available_locales = locales + [:pl]
    rule = lambda do |n|
      next :one if n == 1

      [2, 3, 4].include?(n % 10) && ![12, 13, 14].include?(n % 100) ? :few : :many
    end
    I18n.backend.store_translations(:pl, i18n: { plural: { keys: %i[one few many other], rule: rule } })
    I18n.with_locale(:pl) { yield }
  ensure
    I18n.backend = backend
    I18n.available_locales = locales
  end

  def pages(count)
    E18n.t(one: "1 page", other: "%{count} pages", count: count)
  end

  def test_a_translation_uses_plural_forms_the_source_does_not_have
    with_polish do
      store_yml(:pl, Escriba::KeyDeriver.for_plural(one: "1 page", other: "%{count} pages"),
        { one: "1 strona", few: "%{count} strony", many: "%{count} stron", other: "%{count} strony (inne)" })

      assert_equal ["1 strona", "3 strony", "5 stron", "12 stron", "22 strony"], [1, 3, 5, 12, 22].map { |n| pages(n) }
    end
  end

  def test_a_count_whose_plural_form_is_blank_shows_the_other_form
    with_polish do
      store_yml(:pl, Escriba::KeyDeriver.for_plural(one: "1 page", other: "%{count} pages"),
        { one: "1 strona", few: "", many: "%{count} stron", other: "%{count} strony (inne)" })

      assert_equal ["1 strona", "3 strony (inne)", "5 stron"], [1, 3, 5].map { |n| pages(n) }
    end
  end

  def test_meaning_selects_a_different_entry
    store_yml(:es, Escriba::KeyDeriver.for_singular("Save", meaning: "to store"), "Guardar")
    store_yml(:es, Escriba::KeyDeriver.for_singular("Save", meaning: "to rescue"), "Rescatar")

    I18n.locale = :es
    assert_equal "Guardar", E18n.t("Save", meaning: "to store")
    assert_equal "Rescatar", E18n.t("Save", meaning: "to rescue")
  end

  # ---------------- Untranslated: the source copy, whatever the fallbacks ----------------

  # A backend of its own, since the backend caches each locale's plural rule.
  def with_i18n(available:, default:, fallbacks:)
    before = [I18n.backend, I18n.available_locales, I18n.default_locale, I18n.fallbacks]
    I18n.backend = Escriba::Backend.new
    I18n.available_locales = available
    I18n.default_locale = default
    I18n.fallbacks = I18n::Locale::Fallbacks.new(*fallbacks)
    yield
  ensure
    I18n.backend, I18n.available_locales = before
    I18n.default_locale, I18n.fallbacks = before.last(2)
  end

  def test_the_fallback_chain_does_not_need_the_dev_locale
    with_i18n(available: %i[es ca en], default: :es, fallbacks: [:es]) do
      I18n.with_locale(:ca) do
        assert_equal "Hello Ana", E18n.t("Hello %{name}", name: "Ana")
        assert_equal ["1 item", "7 items"], [1, 7].map { |n| E18n.t(one: "1 item", other: "%{count} items", count: n) }
      end
    end
  end

  def test_the_dev_locale_does_not_need_to_be_available
    with_i18n(available: %i[es ca], default: :es, fallbacks: [:es]) do
      I18n.locale = :ca
      assert_equal "Save", E18n.t("Save")
      assert_equal ["1 item", "7 items"], [1, 7].map { |n| E18n.t(one: "1 item", other: "%{count} items", count: n) }
      assert_equal ["1 sheep", "7 sheep"], [1, 7].map { |n| E18n.t(other: "%{count} sheep", count: n) }
    end
  end

  def test_the_locales_in_the_fallback_chain_come_before_the_source_copy
    with_i18n(available: %i[en pt pt-BR], default: :en, fallbacks: []) do
      store_yml(:pt, Escriba::KeyDeriver.for_singular("Save"), "Guardar")
      store_yml(:"pt-BR", Escriba::KeyDeriver.for_singular("Save"), "")

      I18n.with_locale(:"pt-BR") do
        assert_equal "Guardar", E18n.t("Save")
        assert_equal "Delete", E18n.t("Delete")
      end
    end
  end

  def test_i18n_options_do_not_hide_the_source_copy
    I18n.locale = :es
    assert_equal "Save", E18n.t("Save", fallback: false)
    assert_equal "Save", E18n.t("Save", default: "Other")
    assert_equal "Save", E18n.t("Save", raise: true)
  end

  def test_a_string_without_an_entry_falls_back_to_the_source_copy
    I18n.locale = :es
    assert_equal "Save", E18n.t("Save")
  end

  def test_a_plural_without_an_entry_falls_back_to_the_source_forms
    I18n.locale = :es
    assert_equal "1 item", E18n.t(one: "1 item", other: "%{count} items", count: 1)
    assert_equal "7 items", E18n.t(one: "1 item", other: "%{count} items", count: 7)
  end

  def test_blank_and_whitespace_entries_count_as_missing
    store_yml(:es, Escriba::KeyDeriver.for_singular("Save"), "")
    store_yml(:es, Escriba::KeyDeriver.for_singular("Delete"), "  ")

    I18n.locale = :es
    assert_equal "Save", E18n.t("Save")
    assert_equal "Delete", E18n.t("Delete")
  end

  def test_non_string_scalars_count_as_missing
    # A hand-edited file with unquoted scalars: YAML types them as Integer/true.
    store_yml(:es, Escriba::KeyDeriver.for_singular("Save"), 123)
    store_yml(:es, Escriba::KeyDeriver.for_singular("Enabled"), true)

    I18n.locale = :es
    assert_equal "Save", E18n.t("Save")
    assert_equal "Enabled", E18n.t("Enabled")
  end

  def test_a_blank_plural_form_shows_the_other_form_in_a_locale_without_a_plural_rule
    store_yml(:es, Escriba::KeyDeriver.for_plural(one: "1 file", other: "%{count} files"),
      { one: "", other: "%{count} fitxers" })

    I18n.locale = :es
    assert_equal ["0 fitxers", "1 fitxers", "2 fitxers"],
      [0, 1, 2].map { |n| E18n.t(one: "1 file", other: "%{count} files", count: n) }
  end

  # Without an `other` form the entry can't answer most counts, so the whole
  # entry falls back to the source forms rather than raising.
  def test_a_plural_without_an_other_form_falls_back_to_the_source_forms
    store_yml(:es, Escriba::KeyDeriver.for_plural(one: "1 file", other: "%{count} files"),
      { one: "1 fitxer", other: "" })

    I18n.locale = :es
    assert_equal "5 files", E18n.t(one: "1 file", other: "%{count} files", count: 5)
    assert_equal "1 file", E18n.t(one: "1 file", other: "%{count} files", count: 1)
  end

  # ---------------- Non-Escriba I18n keys still work ----------------

  def test_non_escriba_keys_pass_through_to_the_simple_backend
    I18n.backend.store_translations(:en, hello: "world")
    assert_equal "world", I18n.t("hello")
  end
end
