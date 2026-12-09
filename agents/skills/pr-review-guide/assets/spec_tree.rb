require 'json'
require 'prism'

GROUPS = %i[
  describe context feature example_group shared_examples shared_examples_for shared_context
  xdescribe xcontext xfeature fdescribe fcontext ffeature
].freeze
REQUEST_GROUPS = %i[path get post put patch delete head options response].freeze
EXAMPLES = %i[
  it specify example scenario its pending skip run_test!
  xit xspecify xexample xscenario fit fspecify fexample fscenario
].freeze
SHARED = %i[it_behaves_like it_should_behave_like include_examples].freeze
SETUP = %i[
  let let! subject subject! before after around prepend_before append_after
  given given! let_it_be shared_let include_context
].freeze

def squish(text)
  text.gsub(/\s+/, ' ').strip
end

def literal(node)
  case node
  when Prism::StringNode then [node.unescaped, false]
  when Prism::SymbolNode, Prism::ConstantReadNode, Prism::ConstantPathNode then [node.slice, false]
  else [squish(node.slice), true]
  end
end

def arguments(call)
  (call.arguments&.arguments || []).reject { |arg| arg.type == :keyword_hash_node }
end

def title(call, group)
  args = arguments(call)
  name = call.name
  return ["#{name} #{args.map(&:slice).join(', ')}".strip, true] if SHARED.include?(name)

  if args.empty?
    return [name.to_s, false] if name == :run_test!

    body = call.block&.body&.slice
    return [body ? squish(body)[0, 120] : name.to_s, true]
  end
  parts = (group ? args.first(2) : args.first(1)).map { |arg| literal(arg) }
  parts = parts.first(1) if parts.size == 2 && args[1].type != :string_node
  [parts.map(&:first).join(' '), parts.any?(&:last)]
end

def call_kind(call, in_group)
  return nil unless call.receiver.nil? || call.receiver.slice == 'RSpec'

  name = call.name
  return :group if GROUPS.include?(name) && call.block
  return :group if in_group && REQUEST_GROUPS.include?(name) && call.block && arguments(call).any?
  return :example if in_group && (EXAMPLES.include?(name) || SHARED.include?(name))

  nil
end

def collect(node, in_group, dynamic, out)
  return if node.nil?
  return if node.type == :def_node

  if node.type == :call_node
    kind = call_kind(node, in_group)
    if kind
      text, dyn = title(node, kind == :group)
      entry = {
        kind: kind, keyword: node.name.to_s, title: text, line: node.location.start_line,
        dynamic: dyn || dynamic
      }
      if kind == :group
        entry[:children] = []
        collect(node.block.body, true, dynamic, entry[:children]) if node.block.body
      else
        entry[:source] = squish(node.slice)
      end
      out << entry
      return
    end
    return if in_group && node.receiver.nil? && SETUP.include?(node.name)

    node.child_nodes.each do |child|
      next if child.nil?

      looped = dynamic || (in_group && child.type == :block_node)
      collect(child, in_group, looped, out)
    end
    return
  end
  node.child_nodes.each { |child| collect(child, in_group, dynamic, out) }
end

input = JSON.parse($stdin.read)
result = input.fetch('files').to_h do |key, source|
  parsed = Prism.parse(source)
  tree = []
  collect(parsed.value, false, false, tree)
  errors = parsed.errors.map { |error| "#{error.location.start_line}: #{error.message}" }
  [key, { tree: tree, errors: errors.first(3) }]
end
puts JSON.generate(result)
