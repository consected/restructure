# frozen_string_literal: true

module ExceptionExtensions
  #
  # Converts the short backtrace to a string with newlines.
  def short_string_backtrace
    short_backtrace.join("\n")
  end

  #
  # Returns a filtered backtrace containing only lines from the app and spec directories,
  # or the full backtrace if none found.
  def short_backtrace
    res = backtrace.select { |m| m.include?(Rails.root.join('app').to_s) || m.include?(Rails.root.join('spec').to_s) }
    res = backtrace if res.empty?
    res
  end

  #
  # Returns the exception message as a string.
  def short_string_message
    to_s
  end

  #
  # Returns a filtered backtrace for a specified caller,
  # containing only lines from the app and spec directories,
  # or the full backtrace if none found.
  # Converts the result to a string with newlines.
  def self.short_string_backtrace(from_caller)
    res = from_caller.select do |m|
      m.include?(Rails.root.join('app').to_s) || m.include?(Rails.root.join('spec').to_s)
    end
    res = from_caller if res.empty?
    res.join("\n")
  end

  #
  # Production is a no-op: the debug log must never be written there (the app directory is
  # not writable), so callers do not need their own environment guards. Outside production
  # the message is appended to the tmp debug log, and also printed to stdout in development.
  # Any filesystem failure is reported to the Rails logger rather than raised, so a debug
  # message can never mask the error a caller is actually handling.
  def self.puts_or_tmp_log(msg)
    return if Rails.env.production?

    puts msg and return if Rails.env.development?

    puts msg if ENV['PUTS_TMP_LOG']
    msg = "#{Time.now} #{msg}\n"
    File.write('tmp/test_tmp.log', msg, mode: 'a')
  rescue SystemCallError => e
    Rails.logger.warn "puts_or_tmp_log could not write tmp log: #{e.message}"
  end
end

Exception.include ExceptionExtensions
