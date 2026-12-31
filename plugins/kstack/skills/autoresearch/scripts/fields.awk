# Prints session_id, tool_name, the file path, the command (or prompt), cwd, and agent_id (set only inside a subagent) from hook JSON of any size.
# String tokens are read left to right, so text inside file content is never mistaken for a key.
function un(s) { gsub(/\\\\/, "\001", s); gsub(/\\"/, "\"", s); gsub(/\\\//, "/", s); gsub(/\\n/, "\002", s); gsub(/\\[rt]/, " ", s); gsub(/\001/, "\\", s); return s }
{ d = d $0 " " }
# A newline ends a shell command unless a backslash comes before it.
function lines(s, sep) { gsub(/\\\002/, " ", s); gsub(/\002/, sep, s); return s }
END {
  while (match(d, /"([^"\\]|\\.)*"/)) {
    t = substr(d, RSTART + 1, RLENGTH - 2); pre = substr(d, 1, RSTART - 1); d = substr(d, RSTART + RLENGTH)
    if (d ~ /^[ \t]*:/) { key = t; continue }
    if (pre ~ /^[ \t]*:[ \t]*$/ && !(key in v)) v[key] = un(t)
  }
  printf "%s\n%s\n%s\n%s\n%s\n%s\n", v["session_id"], v["tool_name"], (("file_path" in v) ? v["file_path"] : ("notebook_path" in v) ? v["notebook_path"] : v["path"]), (("command" in v) ? lines(v["command"], " ; ") : lines(v["prompt"], " ")), v["cwd"], v["agent_id"]
}
