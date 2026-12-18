# Count consecutive completed rounds for this node only. Unknown is never a failure.
def decide($s; $prev; $mode; $m; $via; $warp; $enabled):
  ($m.paths // {}) as $p |
  (if $prev.key==$s.key and $prev.mode==$mode and $prev.enabled==$enabled
      and $prev.output==$s.output and $prev.base==$s.base and $prev.hash==$m.hash
      and ($now-($prev.checked//0))<1200 then $prev else {} end) as $old |
  ([$warp[] | select($p[.]>0)] | sort_by($p[.])) as $backups |
  (($backups + ["direct"]) | map(select($p[.]>0)) | sort_by($p[.]) | .[0]) as $best |
  (if ($enabled|not) or $mode=="manual" then [$s.base,"Выбор Zapret Manager"]
   elif $mode!="auto" and $mode!="fastest" then
     if $mode=="direct" or ($warp|index($mode))!=null then [$mode,"Закреплено вручную"]
     else [$via,"Выбранный WARP недоступен"] end
   elif $s.base!="direct" then [$s.base,"В Zapret Manager задан свой маршрут"]
   elif $m==null or ($now-$m.checked)>1200 then [$via,"Ожидание свежего замера"]
   elif $mode=="auto" and $p.direct>0 then ["direct","Прямой путь работает"]
   elif $p[$via]==0 or ($via!="direct" and ($warp|index($via))==null) then
      if $best==null then [$via,"Нет подтверждённого резерва"] else [$best,"Текущий путь недоступен"] end
   elif $mode=="fastest" and $best!=null and $p[$via]>0 and
      ($p[$via]-$p[$best])>=25 and $p[$best]<($p[$via]*0.8) then [$best,"Стабильно меньше задержка"]
   else [$via,(if $p[$via]==null then "Нет достоверного замера" elif $via=="direct" then "Прямой путь работает" else "Резерв работает" end)] end) as $choice |
  $choice[0] as $want |
  (if $want==$via then 0
   elif ($enabled|not) or ($mode!="auto" and $mode!="fastest") or $s.base!="direct" then 1
   elif $want=="direct" and $mode=="auto" and $p[$via]!=0 then 3
   else 2 end) as $need |
  (if $need==0 then 0
   elif $need==1 then 1
   else (if $old.want==$want or ($old.failed==true and $p[$via]==0) then ($old.count//0) else 0 end)
     + (if ($m.checked//0)>($old.checked//0) then 1 else 0 end) end) as $count |
  (if $need>1 and $mode=="fastest" and $p[$via]>0 and ($now-($old.changed//0))<600 then true else false end) as $hold |
  (if $count>=$need and ($hold|not) then $want else $via end) as $next |
  $s+{mode:$mode,enabled:$enabled,via:$next,want:$want,failed:($p[$via]==0 and $next==$via),hash:$m.hash,
      count:(if $next!=$via then 0 else $count end),checked:($m.checked//0),paths:$p,
      changed:(if $next!=$via then $now else ($old.changed//0) end),
      reason:($choice[1]+(if $hold then " · пауза между переключениями" elif $count<$need then " · подтверждение \($count)/\($need)" else "" end))};
. as $inv | $config[0] as $cfg | $plan[0].routes as $routes |
[$inv.nodes[] as $n | $measure[0][$n.key] as $m |
 {name:$n.name,proto:$n.proto,key:$n.key,hash:$n.hash} +
 (if $m.hash==$n.hash then {checked:$m.checked,paths:$m.paths} else {checked:0,paths:{}} end)] as $nodes |
[$inv.sections[] as $s |
 ($routes[$s.output]//{}) as $route |
 (if $route.base==$s.base and ($route.via=="direct" or ($inv.warp|index($route.via))!=null) then $route.via else $s.base end) as $via |
 ([$nodes[] | select(.key==$s.key and .checked>0)][0]) as $m |
 decide($s; ([$old[0].sections[] | select(.id==$s.id)][0]//{}); ($cfg.modes[$s.id]//"manual"); $m; $via; $inv.warp; $cfg.enabled)
] as $secs |
{enabled:$cfg.enabled,updated:$now,sections:$secs,nodes:$nodes,
 routes:([$secs[]|select(.via!=.base)|{key:.output,value:{id,base,via}}]|from_entries)}
