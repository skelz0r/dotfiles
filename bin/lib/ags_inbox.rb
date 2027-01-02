# frozen_string_literal: true

require 'json'
require 'open3'
require 'time'

module AgsInbox
  DEADLINE_MARGIN = 20
  DEFAULT_BUDGET = 240

  class Outage < StandardError; end
  class OutOfTime < StandardError; end

  class Deadline
    def initialize
      given = ENV['AGS_PRECHECK_DEADLINE'].to_s
      @at = given.empty? ? Time.now.to_i + DEFAULT_BUDGET : given.to_i
    end

    def reached?
      Time.now.to_i >= @at - DEADLINE_MARGIN
    end
  end

  class Navette
    def initialize(team:, target:, dry_run:, key_prefix:, type:, marker:)
      @team = team
      @target = target
      @dry_run = dry_run
      @key_prefix = key_prefix
      @type = type
      @marker = marker
    end

    def items
      output, status = read('items', '--json', '--team', @team, '--key-prefix', @key_prefix)
      raise Outage, 'navette injoignable, items non lus' unless status.success?

      JSON.parse(output).each_with_object({}) { |item, index| index[item.fetch('key')] = item }
    rescue JSON::ParserError
      raise Outage, 'navette répond un contenu illisible'
    end

    def written_by_job?(key)
      output, status = read('show', key)
      status.success? && output.include?(@marker)
    end

    def post(key, message)
      arguments = arguments_of(key, message)
      return puts(JSON.pretty_generate(arguments), '') || true if @dry_run

      _, error, status = Open3.capture3(environment, 'navette', 'post', *arguments, stdin_data: JSON.generate(message.fetch(:sentence)))
      Report.failure("navette post #{key} : #{error.strip[0, 300]}") unless status.success?
      status.success?
    end

    private

    def read(*arguments)
      output, notice, status = Open3.capture3(environment, 'navette', *arguments)
      notice.each_line(chomp: true) { |line| Report.progress(line) }
      [output, status]
    end

    def arguments_of(key, message)
      options = message.fetch(:options)
      [
        '--key', key, '--team', @team, '--type', @type,
        '--title', message.fetch(:title), '--description', message.fetch(:description),
        *(['--status', message[:status]] if message[:status]),
        *message.fetch(:links).flat_map { |link| ['--link', link] },
        *options.flat_map { |label| ['--option', label] },
        *(['--target', "dispatch:#{@target}"] if options.any?),
        *('--notify' if message[:notify]),
        '--sentence', '-'
      ]
    end

    def environment
      { 'HERDR_PANE_ID' => nil, 'CLAUDE_CODE_BRIDGE_SESSION_ID' => nil }
    end
  end

  module Text
    module_function

    def plain(value, limit = 80)
      value.to_s.gsub(/[^\p{L}\p{N} .,'&()_#+-]/, ' ').squeeze(' ').strip[0, limit]
    end

    def code(value, limit = 120)
      value.to_s.gsub(/[^A-Za-z0-9_\/#.-]/, '')[0, limit]
    end

    def slug(value)
      value.to_s.unicode_normalize(:nfd).gsub(/\p{Mn}/, '').downcase.gsub(/[^a-z0-9]+/, '-').gsub(/\A-|-\z/, '')[0, 60]
    end

    def thousands(number)
      number.to_s.reverse.scan(/\d{1,3}/).join(' ').reverse
    end

    def count(number, singular, plural = "#{singular}s")
      "#{number} #{number > 1 ? plural : singular}"
    end
  end

  module Report
    module_function

    def warning(message)
      path = ENV['AGS_PRECHECK_WARNINGS'].to_s
      path.empty? ? warn("warning: #{message}") : append(path, message)
    end

    def progress(message)
      path = ENV['AGS_PRECHECK_LOG'].to_s
      append(path, "#{Time.now.utc.strftime('%H:%M:%S')} #{message}") unless path.empty?
    end

    def failure(message)
      failures << message
    end

    def failures
      @failures ||= []
    end

    def append(path, line)
      File.write(path, "#{line}\n", mode: 'a')
    end
  end
end
