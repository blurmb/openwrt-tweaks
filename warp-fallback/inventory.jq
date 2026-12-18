# The same node may occur in multiple regional lists. Measure it once via s2.
($spec[0].outputs) as $out | ($status[0].outputs) as $live |
[split("\n")[] | split("\t") | select(length >= 6) |
 {id:.[0],title:.[1],proto:.[2],index:(.[3]|tonumber),name:.[4],hash:.[5]}] as $rows |
[$rows[]|select(.id=="s2") | . + {key:(.proto+"-"+(.index|tostring))}] as $nodes |
{nodes:$nodes, sections:[
 $rows | group_by(.id)[] |
 . as $pool | .[0].id as $id | ("zm_vpn"+$id[1:]) as $root |
 ($live[$root].group.selected // $out[$root].members[0] // $root) as $key |
 $out[$key] as $o | select($o.kind=="tunnel" and $o.subscription==("/etc/zm-steer/sec/"+$id+"/sub.txt")) |
 [$pool[] | select(.proto==$o.protocol)] as $candidates |
 ($live[$key][$o.protocol].node // "") as $name |
 # A pinned server may be down while the live snapshot still names its predecessor.
 ([$candidates[]|select(.name==$name and (.index as $i |
   ($o.nodes==null or ($o.nodes|index($i))!=null)))][0] //
   [$candidates[] | select(.index==($o.nodes[0]//0))][0]) as $sel |
 ([$nodes[]|select(.proto==$o.protocol and .name==$sel.name)] | if length==1 then .[0] else null end) as $n |
 {id:$id,name:$pool[0].title,output:$key,node:$sel.name,proto:$o.protocol,key:$n.key,base:($o.over//"direct")}
], warp:[["zmwarp","zmwarp2","zmwarp3"][] as $p | select($out[$p].kind=="interface" and $out[$p].device==$p and $live[$p].up) | $p]}
