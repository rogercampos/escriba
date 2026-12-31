# frozen_string_literal: true

require "test_helper"
require "tmpdir"

class TestYmlDumper < Minitest::Test
  def setup
    Escriba.reset_config!
    Escriba.config.available_locales = %i[en es it]
  end

  def teardown
    Escriba.reset_config!
    I18n.backend.reload!
  end

  # What rails-i18n stores for a locale: the plural forms its rule picks from.
  def declare_plural_forms(locale, forms)
    I18n.backend.store_translations(locale, i18n: { plural: { keys: forms } })
  end

  def singular(copy, meaning: nil)
    Escriba::SourceExtractor::ExtractedString.new(
      key: Escriba::KeyDeriver.for_singular(copy, meaning: meaning), source_copy: copy, meaning: meaning,
      plural: false, interpolation_names: Escriba::KeyDeriver.interpolation_names(copy)
    )
  end

  def plural(**forms)
    Escriba::SourceExtractor::ExtractedString.new(
      key: Escriba::KeyDeriver.for_plural(**forms), source_copy: forms.transform_keys(&:to_s), meaning: nil,
      plural: true, interpolation_names: forms.values.flat_map { |v| Escriba::KeyDeriver.interpolation_names(v) }.uniq
    )
  end

  def dump(dir, *extracted)
    Escriba::YmlDumper.new(dir: dir, extracted: extracted).dump!
  end

  def write_yml(dir, locale, entries)
    File.write(File.join(dir, "escriba.#{locale}.yml"), YAML.dump(locale.to_s => { "escriba" => entries }))
  end

  def entries(dir, locale)
    YAML.safe_load(File.read(File.join(dir, "escriba.#{locale}.yml"), encoding: Encoding::UTF_8)).dig(locale.to_s, "escriba")
  end

  def test_writes_a_skeleton_file_per_translated_locale_and_none_for_the_dev_locale
    save = singular("Save")

    Dir.mktmpdir do |dir|
      files = dump(dir, save)

      assert_equal %w[escriba.es.yml escriba.it.yml], files.map { |f| File.basename(f) }
      assert_equal({ save.key => "" }, entries(dir, :es))
      assert_equal({ save.key => "" }, entries(dir, :it))
    end
  end

  def test_keeps_the_values_already_in_the_files
    save = singular("Save")
    delete = singular("Delete")

    Dir.mktmpdir do |dir|
      write_yml(dir, :es, { save.key => "Guardar" })

      dump(dir, save, delete)

      assert_equal({ delete.key => "", save.key => "Guardar" }, entries(dir, :es))
    end
  end

  # Read as a pattern, the directory would match none of its files, and the
  # dump would write over them as if they didn't exist.
  def test_keeps_the_values_in_a_directory_whose_name_has_glob_characters
    save = singular("Save")

    Dir.mktmpdir do |parent|
      dir = File.join(parent, "shop [v2] {a,b}")
      Dir.mkdir(dir)
      write_yml(dir, :es, { save.key => "Guardar" })
      write_yml(dir, :fr, { save.key => "Enregistrer" })

      dump(dir, save)

      assert_equal({ save.key => "Guardar" }, entries(dir, :es))
      assert_equal %w[escriba.es.yml escriba.it.yml], Dir.children(dir).sort
    end
  end

  # YAML reads a bare `no:` as false, so the locale has to be quoted for the
  # file to be found again under its own name.
  def test_keeps_the_values_of_a_locale_whose_code_yaml_reads_as_a_boolean
    Escriba.config.available_locales = %i[en no]
    save = singular("Save")

    Dir.mktmpdir do |dir|
      path = File.join(dir, "escriba.no.yml")
      dump(dir, save)
      File.write(path, File.read(path, encoding: Encoding::UTF_8).sub("#{save.key}: ''", "#{save.key}: Lagre"))

      dump(dir, save, singular("Delete"))

      assert_equal "Lagre", entries(dir, :no)[save.key]
    end
  end

  # About one key in 2,000 is all digits, which YAML reads as a number unless
  # it is quoted.
  def test_a_translation_whose_key_is_all_digits_is_kept_and_served
    item = singular("Item 749")
    assert_equal "4920908572645120", item.key

    Dir.mktmpdir do |dir|
      write_yml(dir, :es, { item.key => "Elemento 749" })
      dump(dir, item)
      path = File.join(dir, "escriba.es.yml")
      I18n.load_path += [path]
      I18n.backend.reload!

      assert_equal "Elemento 749", I18n.with_locale(:es) { E18n.t("Item 749") }
    ensure
      I18n.load_path -= [path]
    end
  end

  def test_keeps_values_yaml_could_misread_exactly_as_they_are
    values = ["yes", "123", "2026-01-01", "Nota: # 1", "- guión", " con espacios ", "Dos\nlíneas\n", "Final\n\n",
      "\"comillas\" y 'simples'", "palabra " * 40]
    strings = values.each_index.map { |i| singular("Copy #{i}") }
    translations = strings.map(&:key).zip(values).to_h

    Dir.mktmpdir do |dir|
      write_yml(dir, :es, translations)

      dump(dir, *strings)

      assert_equal translations, entries(dir, :es)
    end
  end

  # A file copied from another locale's, its first line left as it was.
  def test_refuses_to_overwrite_a_file_whose_top_level_key_is_not_its_locale
    save = singular("Save")

    Dir.mktmpdir do |dir|
      path = File.join(dir, "escriba.it.yml")
      content = YAML.dump("es" => { "escriba" => { save.key => "Salva" } })
      File.write(path, content)

      error = assert_raises(Escriba::InvalidDumpFile) { dump(dir, save) }

      assert_equal %(#{path}: the top-level key must be "it"), error.message
      assert_equal content, File.read(path)
    end
  end

  # Slips of a hand edit that leave the values somewhere the dump doesn't read.
  def test_refuses_to_overwrite_a_file_whose_entries_are_not_a_map_under_its_locale
    save = singular("Save")
    misplaced = {
      "escriba at the top level" => "es:\nescriba:\n  #{save.key}: Guardar\n",
      "entries directly under the locale" => "es:\n  #{save.key}: Guardar\n",
      "no space after the colon" => "es:\n  escriba:\n    #{save.key}:Guardar\n",
      "a list" => "es:\n  escriba:\n    - #{save.key}: Guardar\n",
    }

    misplaced.each do |slip, content|
      Dir.mktmpdir do |dir|
        path = File.join(dir, "escriba.es.yml")
        File.write(path, content)

        error = assert_raises(Escriba::InvalidDumpFile, slip) { dump(dir, save) }

        assert_equal %(#{path}: the entries must be a map of keys to values under "es" > "escriba"), error.message
        assert_equal content, File.read(path), slip
      end
    end
  end

  def test_drops_entries_for_strings_no_longer_in_the_source
    save = singular("Save")

    Dir.mktmpdir do |dir|
      write_yml(dir, :es, { save.key => "Guardar", "f" * 16 => "Huérfano" })

      dump(dir, save)

      assert_equal({ save.key => "Guardar" }, entries(dir, :es))
    end
  end

  def test_deletes_dumps_of_locales_no_longer_translated_but_leaves_other_yml_files_alone
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "escriba.fr.yml"), "fr:\n")
      File.write(File.join(dir, "escriba.en.yml"), "en:\n")
      File.write(File.join(dir, "devise.en.yml"), "en:\n")

      dump(dir, singular("Save"))

      assert_equal %w[devise.en.yml escriba.es.yml escriba.it.yml], Dir.children(dir).sort
    end
  end

  def test_dumps_plural_values_in_cldr_order_and_plural_skeletons_from_the_source_forms
    files = plural(one: "1 file", other: "%{count} files")

    Dir.mktmpdir do |dir|
      write_yml(dir, :es, { files.key => { "other" => "%{count} fitxers", "one" => "1 fitxer" } })

      dump(dir, files)

      assert_equal({ "one" => "1 fitxer", "other" => "%{count} fitxers" }, entries(dir, :es)[files.key])
      assert_match(/one: 1 fitxer\n.*other:/m, File.read(File.join(dir, "escriba.es.yml"), encoding: Encoding::UTF_8))
      assert_equal({ "one" => "", "other" => "" }, entries(dir, :it)[files.key])
    end
  end

  def test_plural_entries_get_a_slot_for_every_form_their_locale_uses
    files = plural(one: "1 file", other: "%{count} files")
    declare_plural_forms(:es, %i[one few many other])

    Dir.mktmpdir do |dir|
      write_yml(dir, :es, { files.key => { "one" => "1 plik", "other" => "%{count} plików", "few" => "%{count} pliki" } })

      dump(dir, files)

      assert_equal({ "one" => "1 plik", "few" => "%{count} pliki", "many" => "", "other" => "%{count} plików" },
        entries(dir, :es)[files.key])
      assert_equal({ "one" => "", "other" => "" }, entries(dir, :it)[files.key])

      File.delete(File.join(dir, "escriba.es.yml"))
      dump(dir, files)

      assert_equal({ "one" => "", "few" => "", "many" => "", "other" => "" }, entries(dir, :es)[files.key])
    end
  end

  def test_annotates_entries_with_the_source_copy_and_meaning
    Dir.mktmpdir do |dir|
      dump(dir, singular("Save", meaning: "verb, button label"))
      content = File.read(File.join(dir, "escriba.es.yml"), encoding: Encoding::UTF_8)

      assert_includes content, "# Save"
      assert_includes content, "# meaning: verb, button label"
    end
  end

  def test_comments_every_line_of_a_multi_line_copy_and_meaning
    strings = [
      singular("Dear customer,\nthank you", meaning: "email opening,\nformal"),
      singular("Old\rMac"),
      singular("Line\u2028separator"),
    ]

    Dir.mktmpdir do |dir|
      dump(dir, *strings)
      content = File.read(File.join(dir, "escriba.es.yml"), encoding: Encoding::UTF_8)

      assert_includes content,
        "    # Dear customer,\n    # thank you\n    # meaning: email opening,\n    # formal\n    #{strings.first.key}: ''\n"
      assert_equal strings.map(&:key).sort, entries(dir, :es).keys.sort
    end
  end

  def test_orders_entries_by_source_copy_then_meaning
    Dir.mktmpdir do |dir|
      dump(dir, singular("Save", meaning: "to store"), singular("Delete"), singular("Save", meaning: "to rescue"))
      content = File.read(File.join(dir, "escriba.es.yml"), encoding: Encoding::UTF_8)

      comments = content.scan(/# (?:meaning: )?(.+)$/).flatten.drop(2) # past the header
      assert_equal ["Delete", "Save", "to rescue", "Save", "to store"], comments
    end
  end

  def test_contents_previews_what_dump_writes
    Dir.mktmpdir do |dir|
      dumper = Escriba::YmlDumper.new(dir: dir, extracted: [singular("Save")])
      contents = dumper.contents

      assert_equal %w[escriba.es.yml escriba.it.yml], contents.keys.map { |path| File.basename(path) }
      dumper.dump!
      assert_equal contents, contents.keys.to_h { |path| [path, File.read(path)] }
    end
  end

  def test_an_empty_catalog_still_writes_the_files
    Dir.mktmpdir do |dir|
      dump(dir)

      assert_equal({ "es" => { "escriba" => {} } }, YAML.safe_load(File.read(File.join(dir, "escriba.es.yml"), encoding: Encoding::UTF_8)))
    end
  end

  def test_a_file_with_invalid_yaml_is_named
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "escriba.es.yml"), "es:\n  escriba: [\n")

      error = assert_raises(Escriba::InvalidDumpFile) { dump(dir, singular("Save")) }
      assert_includes error.message, "escriba.es.yml"
    end
  end
end
