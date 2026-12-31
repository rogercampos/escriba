# frozen_string_literal: true

require "test_helper"
require "tmpdir"
require "fileutils"

class TestSourceExtractor < Minitest::Test
  def extract(code, file: "sample.rb")
    Dir.mktmpdir do |dir|
      path = File.join(dir, file)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, code)
      extractor = Escriba::SourceExtractor.new(paths: [dir])
      return [extractor.strings, extractor.dynamic_calls]
    end
  end

  def test_extracts_singular_calls_with_the_runtime_key
    strings, dynamic = extract(<<~RUBY)
      class Thing
        def label = E18n.t("Save")
      end
    RUBY

    assert_empty dynamic
    assert_equal 1, strings.size
    entry = strings.first
    assert_equal Escriba::KeyDeriver.for_singular("Save"), entry.key
    assert_equal "Save", entry.source_copy
    refute entry.plural
    assert_equal 2, entry.line
  end

  def test_meaning_changes_the_key_and_is_recorded
    strings, = extract(%(E18n.t("Save", meaning: "to store")))

    assert_equal Escriba::KeyDeriver.for_singular("Save", meaning: "to store"), strings.first.key
    assert_equal "to store", strings.first.meaning
  end

  def test_records_interpolation_names
    strings, = extract(%(E18n.t("Hello %{name}", name: user.name)))

    assert_equal ["name"], strings.first.interpolation_names
  end

  def test_extracts_adjacent_literal_string_concatenation
    strings, dynamic = extract(<<~RUBY)
      E18n.t(
        "Run %{count} expert checks on any URL — security headers, " \\
        "SSL and DNS. Scheduled monitoring included.",
        count: total
      )
      E18n.t("One " "Two", meaning: "first " "part")
    RUBY

    assert_empty dynamic
    joined = "Run %{count} expert checks on any URL — security headers, SSL and DNS. Scheduled monitoring included."
    assert_equal [joined, "One Two"], strings.map(&:source_copy).sort_by(&:length).reverse
    assert_equal Escriba::KeyDeriver.for_singular(joined), strings.find { |s| s.source_copy == joined }.key
    assert_equal "first part", strings.find { |s| s.source_copy == "One Two" }.meaning
  end

  def test_concatenation_with_true_interpolation_is_still_dynamic
    strings, dynamic = extract(<<~'RUBY')
      E18n.t("Hello " "there #{name}")
    RUBY

    assert_empty strings
    assert_equal 1, dynamic.size
  end

  def test_extracts_plural_calls
    strings, dynamic = extract(%(E18n.t(one: "1 file", other: "%{count} files", count: n)))

    assert_empty dynamic
    entry = strings.first
    assert_equal Escriba::KeyDeriver.for_plural(one: "1 file", other: "%{count} files"), entry.key
    assert entry.plural
    assert_equal({ "one" => "1 file", "other" => "%{count} files" }, entry.source_copy)
    assert_equal ["count"], entry.interpolation_names
  end

  def test_matches_qualified_receivers
    strings, = extract(<<~RUBY)
      Escriba::E18n.t("One")
      ::E18n.t("Two")
    RUBY

    assert_equal %w[One Two], strings.map(&:source_copy).sort
  end

  def test_ignores_other_receivers
    strings, dynamic = extract(<<~RUBY)
      I18n.t("not.escriba")
      t("helper call")
      Foo.t("other")
      E18n.t("Kept")
    RUBY

    assert_equal ["Kept"], strings.map(&:source_copy)
    assert_empty dynamic
  end

  def test_dynamic_copy_is_reported_not_extracted
    strings, dynamic = extract(<<~RUBY)
      E18n.t(some_variable)
      E18n.t("Hi \#{name}")
      E18n.t("Save", meaning: dynamic_meaning)
    RUBY

    assert_empty strings
    assert_equal [1, 2, 3], dynamic.map(&:line).sort
  end

  def test_extracts_nested_calls_and_dedupes_by_key
    strings, = extract(<<~RUBY)
      E18n.t("Outer %{x}", x: E18n.t("Inner"))
      E18n.t("Inner")
    RUBY

    assert_equal ["Inner", "Outer %{x}"], strings.map(&:source_copy).sort
  end

  def test_tracks_one_occurrence_per_call_site_even_when_strings_dedupes
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "sample.rb"), <<~RUBY)
        E18n.t("Save")
        E18n.t("Save")
        E18n.t("Cancel")
      RUBY
      extractor = Escriba::SourceExtractor.new(paths: [dir])

      assert_equal 2, extractor.strings.size
      assert_equal 3, extractor.occurrences.size
      counts = extractor.occurrences.group_by(&:key).transform_values(&:size)
      assert_equal 2, counts[Escriba::KeyDeriver.for_singular("Save")]
      assert_equal 1, counts[Escriba::KeyDeriver.for_singular("Cancel")]
      assert_equal [1, 2], extractor.occurrences.select { |o| o.line != 3 }.map(&:line).sort
    end
  end

  def test_occurrences_keep_each_call_site_interpolation_names
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "sample.rb"), <<~RUBY)
        E18n.t("Edit %{name}", name: a)
        E18n.t("Edit %{title}", title: b)
      RUBY
      extractor = Escriba::SourceExtractor.new(paths: [dir])

      assert_equal 1, extractor.strings.size
      assert_equal [["name"], ["title"]], extractor.occurrences.map(&:interpolation_names)
    end
  end

  def test_a_file_that_fails_to_compile_is_reported_and_does_not_abort_the_run
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "bad.erb"), "\xE9 <%= E18n.t(\"x\") %>".b)
      File.write(File.join(dir, "good.rb"), %(E18n.t("Still extracted")))
      extractor = Escriba::SourceExtractor.new(paths: [dir])

      assert_equal ["Still extracted"], extractor.strings.map(&:source_copy)
      assert_equal 1, extractor.failed_files.size
      assert_includes extractor.failed_files.first.file, "bad.erb"
    end
  end

  def test_extracts_non_ascii_copy
    strings, = extract(%(<p><%= E18n.t("Désolé") %></p>), file: "views/sorry.html.erb")

    assert_equal ["Désolé"], strings.map(&:source_copy)
    assert_equal Encoding::UTF_8, strings.first.source_copy.encoding
  end

  def test_extracts_from_erb_views
    strings, = extract(<<~ERB, file: "views/home.html.erb")
      <h1><%= E18n.t("From the view") %></h1>
      <p><% if cond %><%= E18n.t(one: "1 item", other: "%{count} items", count: n) %><% end %></p>
    ERB

    assert_equal 2, strings.size
    assert_includes strings.map(&:source_copy), "From the view"
  end

  def test_extracts_from_erb_block_helpers
    strings, dynamic = extract(<<~ERB, file: "views/posts/new.html.erb")
      <%= form_with(url: "/posts") do |f| %>
        <%= f.label :title, E18n.t("Title") %>
      <% end %>
      <%= link_to "/posts" do %><%= E18n.t("Back") %><% end %>
    ERB

    assert_empty dynamic
    assert_equal [["Title", 2], ["Back", 4]], strings.map { |s| [s.source_copy, s.line] }
  end

  def test_extracts_from_layouts_that_yield
    strings, = extract(<<~ERB, file: "views/layouts/application.html.erb")
      <body>
        <%= yield %>
        <footer><%= E18n.t("Footer") %></footer>
      </body>
    ERB

    assert_equal [["Footer", 3]], strings.map { |s| [s.source_copy, s.line] }
  end

  def test_extracts_calls_from_rake_files
    strings, dynamic = extract(<<~RAKE, file: "tasks/posts.rake")
      namespace :posts do
        task :announce do
          puts E18n.t("New posts this week")
        end
      end
    RAKE

    assert_empty dynamic
    assert_equal [["New posts this week", 3]], strings.map { |s| [s.source_copy, s.line] }
    assert_match(/posts\.rake\z/, strings.first.file)
  end

  # Read as a pattern, the directory would match nothing: no strings and no
  # failed files, as if the source had no copy at all.
  def test_extracts_from_a_directory_whose_name_has_glob_characters
    Dir.mktmpdir do |dir|
      path = File.join(dir, "shop [v2] {a,b}")
      FileUtils.mkdir_p(File.join(path, "models"))
      File.write(File.join(path, "models", "post.rb"), %(E18n.t("Save")))
      extractor = Escriba::SourceExtractor.new(paths: [path])

      assert_equal [["Save", File.join(path, "models", "post.rb")]],
        extractor.strings.map { |s| [s.source_copy, s.file] }
    end
  end

  def test_a_file_with_invalid_syntax_is_reported_as_failed
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "broken.rb"), 'def label = E18n.t("Lost",')
      File.write(File.join(dir, "broken.html.erb"), '<% if x %><%= E18n.t("Lost too") %>')
      extractor = Escriba::SourceExtractor.new(paths: [dir])

      assert_empty extractor.strings
      assert_equal ["broken.html.erb", "broken.rb"], extractor.failed_files.map { |f| File.basename(f.file) }
      extractor.failed_files.each { |failure| assert_match(/\Aline \d+: \S/, failure.message) }
    end
  end

  # The extractor reads the copy from the source text and the runtime gets it
  # from Ruby: a literal they read differently would have a translation in the
  # file that is never shown.
  def test_every_way_of_writing_a_literal_gets_the_key_the_runtime_looks_up
    calls = [
      %q(E18n.t('It\'s "done" \n')),
      %q[E18n.t(%q(Terms (v2)))],
      %q(E18n.t("Caf\u00e9\tand\n  tea")),
      %q(E18n.t("One " 'two', :meaning => "a " "number")),
      %q(E18n.t("Hello %{name}", **{ name: "Ana" })),
      %q(E18n.t(other: "%{count} posts", one: "1 post", count: 1)),
      %q(::E18n.t "Bare call"),
      %(E18n.t(<<~TEXT, name: "Ana")\n  Dear %{name},\n\n    your order is ready.\nTEXT\n),
    ]

    calls.each do |call|
      strings, dynamic = extract(call)
      assert_equal [1, 0], [strings.size, dynamic.size], call

      entry = strings.first
      value = entry.plural ? entry.source_copy.transform_values { "Traducido" } : "Traducido"
      I18n.backend.store_translations(:es, escriba: { entry.key => value })

      assert_equal "Traducido", I18n.with_locale(:es) { eval(call) }, call
    end
  ensure
    I18n.backend.reload!
  end

  def test_calls_the_runtime_rejects_are_reported
    strings, dynamic = extract(<<~RUBY)
      E18n.t
      E18n.t(one: "1 post", count: n)
      E18n.t("Post", "Posts")
      E18n.t(one: "1 post", other: "%{count} posts")
      E18n.t("Post", other: "%{count} posts", count: n)
      E18n.t("Kept")
    RUBY

    assert_equal ["Kept"], strings.map(&:source_copy)
    assert_equal [1, 2, 3, 4, 5], dynamic.map(&:line)
  end

  def test_a_plural_may_take_its_count_from_a_splat
    strings, = extract(%(E18n.t(one: "1 post", other: "%{count} posts", **options)))

    assert_equal [{ "one" => "1 post", "other" => "%{count} posts" }], strings.map(&:source_copy)
  end

  def message_lines(code, kind)
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "post.rb"), code)
      extractor = Escriba::SourceExtractor.new(paths: [dir])
      lines = extractor.public_send(kind).map(&:line)
      assert_empty extractor.failed_files
      return lines
    end
  end

  def test_finds_validation_messages_written_as_bare_strings
    code = <<~'RUBY'
      validates :title, presence: { message: "is needed" }
      validates :title, length: { maximum: 9, too_long: "is over %{count}" }
      validates_format_of :slug, with: /a/, message: "is " "odd"
      validates_with SlugValidator, message: "is odd"
      errors.add(:base, "Nothing to publish")
      record.errors.add :title, "is like #{other.title}"
      errors.add(:title, :taken, message: "is taken")
    RUBY

    assert_equal (1..7).to_a, message_lines(code, :bare_validation_messages)
  end

  # The last line shows the scan ran: only it is a bare validation message.
  def test_strings_that_are_not_validation_messages_are_left_alone
    code = <<~'RUBY'
      validates :title, presence: { message: ->(*) { E18n.t("is needed") } }
      validates :state, inclusion: { in: ["draft", "live"], message: :invalid }
      errors.add(:title, E18n.t("is taken"))
      errors.add(:title, :taken)
      errors.add(:base, "#{first}: #{second}")
      Result.new(status: "skipped", message: "Took too long")
      list.add(:title, "Something")
      errors.add(:base, "Bare")
    RUBY

    assert_equal [8], message_lines(code, :bare_validation_messages)
  end

  def test_finds_validation_messages_translated_when_the_class_loads
    code = <<~'RUBY'
      validates :title, presence: { message: E18n.t("is needed") }
      validates :title, length: { maximum: 9, too_long: E18n.t("is over %{count}") }
      validates_format_of :slug, with: /a/, message: ::E18n.t("is odd")
      validates :title, presence: { message: E18n.t("is needed").upcase }
      validates :title, presence: { message: "#{E18n.t("is needed")}." }
      validates :title, presence: { message: strict? ? E18n.t("is needed") : :blank }
    RUBY

    assert_equal (1..6).to_a, message_lines(code, :load_time_validation_messages)
  end

  # The last line shows the scan ran: only it is translated when the class loads.
  def test_validation_messages_translated_on_each_validation_are_left_alone
    code = <<~'RUBY'
      validates :title, presence: { message: ->(*) { E18n.t("is needed") } }
      validates :title, presence: { message: proc { E18n.t("is needed") } }
      validates :title, presence: { message: :blank }, if: -> { E18n.t("Post") }
      validates(:title, presence: { message: "is needed" })
      validates_each(:title) { |record, name, _| record.errors.add(name, message: E18n.t("is odd")) }
      errors.add(:title, E18n.t("is taken"))
      errors.add(:title, :taken, message: E18n.t("is taken"))
      validates :title, presence: { message: E18n.t("is needed") }
    RUBY

    assert_equal [8], message_lines(code, :load_time_validation_messages)
  end
end
