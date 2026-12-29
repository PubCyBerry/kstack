# Prints session_id, tool_name, the file path, the command (or prompt), and cwd from hook JSON of any size.
# String tokens are read left to right, so text inside file content is never mistaken for a key.
function un(s) { gsub(/\\\\/, "\001", s); gsub(/\\"/, "\"", s); gsub(/\\\//, "/", s); gsub(/\\[nrt]/, " ", s); gsub(/\001/, "\\", s); return s }
{ d = d $0 " " }
END {
  while (match(d, /"([^"\\]|\\.)*"/)) {
    t = substr(d, RSTART + 1, RLENGTH - 2); pre = substr(d, 1, RSTART - 1); d = substr(d, RSTART + RLENGTH)
    if (d ~ /^[ \t]*:/) { key = t; continue }
    if (pre ~ /^[ \t]*:[ \t]*$/ && !(key in v)) v[key] = un(t)
  }
  printf "%s\n%s\n%s\n%s\n%s\n", v["session_id"], v["tool_name"], (("file_path" in v) ? v["file_path"] : ("notebook_path" in v) ? v["notebook_path"] : v["path"]), (("command" in v) ? v["command"] : v["prompt"]), v["cwd"]
}
