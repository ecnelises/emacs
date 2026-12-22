# SPDX-License-Identifier: GPL-3.0-or-later
# A child interpreter for explicitly confirmed Ruby blocks.
require "json"

def block_context
  binding
end

context = block_context
persistent = ARGV.first == "session"
$stdin = File.open(File::NULL, "r")
STDIN.each_line do |line|
  data = JSON.parse(line)
  data.fetch("vars").each { |name, value| context.local_variable_set(name.to_sym, value) }
  if persistent && data["interactive"]
    begin
      result = context.eval(data.fetch("body"), "<org>")
      context.local_variable_set(:_, result)
      puts "=> #{result.inspect}"
    rescue StandardError, SyntaxError => e
      puts "#{e.class}: #{e.message}"
    end
  elsif data.fetch("value")
    original = $stdout
    File.open(File::NULL, "w") do |sink|
      begin
        $stdout = sink
        value = context.eval(data.fetch("body"), "<org>")
      ensure
        $stdout = original
      end
      puts(value.is_a?(Array) ? JSON.generate(value) : value.to_s)
    end
  else
    context.eval(data.fetch("body"), "<org>")
  end
  break unless persistent
  STDOUT.write("\0")
  STDOUT.flush
end
