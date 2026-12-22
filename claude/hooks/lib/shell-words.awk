# Split a shell command into its simple commands, one word per line, each
# command ended by a line holding \036. Quotes are removed, a newline inside
# a word becomes \037. Command substitutions are commands of their own, also
# inside double quotes. Redirections, comments and heredoc bodies are left
# out. A case pattern inside $(...) ends the substitution too early.

function start_command() {
  depth++
  words[depth] = word[depth] = ""
  has_word[depth] = is_target[depth] = heredoc[depth] = 0
}

function end_word() {
  if (!has_word[depth]) return
  if (heredoc[depth]) {
    delimiter[++pending] = word[depth]
    strips_tabs[pending] = (heredoc[depth] == 2)
    heredoc[depth] = 0
  } else if (is_target[depth]) {
    is_target[depth] = 0
  } else {
    words[depth] = words[depth] word[depth] "\n"
  }
  word[depth] = ""
  has_word[depth] = 0
}

function end_command() {
  end_word()
  if (words[depth] != "") printf "%s\036\n", words[depth]
  words[depth] = ""
  is_target[depth] = heredoc[depth] = 0
}

function open_frame(kind, is_arithmetic) {
  frame[++frames] = kind
  arithmetic[frames] = is_arithmetic
  if (kind != "\"") start_command()
}

function close_frame() {
  if (frame[frames] != "\"") {
    end_command()
    depth--
  }
  frames--
}

function add(text) {
  word[depth] = word[depth] text
  has_word[depth] = 1
}

function open_substitution() {
  add("$()")
  open_frame("(", character[position + 1] == "(")
}

function read_redirection(operator) {
  if (word[depth] ~ /^[0-9]+$/) {
    word[depth] = ""
    has_word[depth] = 0
  } else {
    end_word()
  }
  if (operator == "<" && character[position + 1] == "<" && character[position + 2] != "<") {
    position++
    heredoc[depth] = 1
    if (character[position + 1] == "-") {
      position++
      heredoc[depth] = 2
    }
    return
  }
  while (position < length_of_line && character[position + 1] ~ /[<>&|]/) position++
  is_target[depth] = 1
}

BEGIN {
  start_command()
}

pending && !single_quoted && frame[frames] != "\"" && !continued {
  body_line = $0
  if (strips_tabs[current + 1]) sub(/^\t+/, "", body_line)
  if (body_line == delimiter[current + 1]) current++
  if (current == pending) current = pending = 0
  next
}

{
  delete character
  length_of_line = split($0, character, "")
  continued = 0
  for (position = 1; position <= length_of_line; position++) {
    c = character[position]
    following = character[position + 1]

    if (single_quoted) {
      if (c == "'") single_quoted = 0
      else if (single_quoted == 2 && c == "\\") { add(following); position++ }
      else add(c)
      continue
    }

    if (c == "\\") {
      if (position == length_of_line) continued = 1
      else { add(following); position++ }
      continue
    }
    if (c == "$" && following == "(") {
      position++
      open_substitution()
      continue
    }
    if (c == "`") {
      if (frame[frames] == "`") close_frame()
      else { add("$()"); open_frame("`", 0) }
      continue
    }

    if (frame[frames] == "\"") {
      if (c == "\"") frames--
      else add(c)
      continue
    }

    if (c == "'") {
      single_quoted = 1
      if (character[position - 1] == "$" && word[depth] ~ /\$$/) {
        single_quoted = 2
        sub(/\$$/, "", word[depth])
      }
      add("")
    }
    else if (c == "\"") { add(""); open_frame("\"", 0) }
    else if (c == " " || c == "\t" || c == "\r") end_word()
    else if (c == "#" && !has_word[depth]) break
    else if (c == "(") {
      end_command()
      open_frame("(", following == "(" || arithmetic[frames])
    }
    else if (c == ")") {
      if (frame[frames] == "(") close_frame()
      else end_command()
    }
    else if ((c == "<" || c == ">") && arithmetic[frames]) add(c)
    else if ((c == "<" || c == ">") && following == "(") { position++; open_substitution() }
    else if (c == "<" || c == ">") read_redirection(c)
    else if (c == "&" && following == ">") read_redirection(c)
    else if (c == ";" || c == "|" || c == "&") end_command()
    else add(c)
  }
  if (continued) next
  if (single_quoted || frame[frames] == "\"") add("\037")
  else end_command()
}

END {
  while (frames > 0) close_frame()
  end_command()
}
