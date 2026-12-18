// Embedded inside Zapret Manager's Steer view by ui.sh.
var wfTab = (function() {
	var routes = { direct: 'Напрямую', zmwarp: 'WARP 1', zmwarp2: 'WARP 2', zmwarp3: 'WARP 3' };
	var modes = { auto: 'Авто · WARP в резерве', fastest: 'По задержке', manual: 'Управляет Zapret Manager' };
	Object.keys(routes).forEach(function(k) { modes[k] = routes[k]; });
	var pane = panes.wf = E('div', {}), active = false, timer, reading = false, saving = false, state;
	var summary = E('div', { 'class': 'zm-actions', 'aria-live': 'polite' }, 'Загружаю состояние…');
	var alert = E('div', { 'class': 'zm-hint', role: 'alert' });
	var groups = E('div', { 'class': 'zm-cards zm-cards-2', style: 'margin:14px 0' });
	var matrix = E('div', { style: 'overflow-x:auto' });
	var pause = button('Пауза', function() { send('wf_mode', state.enabled ? 'all|off' : 'all|auto'); });
	var probe = button('Проверить все', function() { send('wf_probe', 'all'); });
	var order = select('Сортировка узлов', { proto: 'По протоколу', name: 'По названию', direct: 'По задержке напрямую' }, drawNodes);
	var failed = E('input', { type: 'checkbox', change: drawNodes });
	var title = E('summary', { style: 'cursor:pointer;font-weight:600' }, 'Все узлы');
	var nodes = E('details', { 'class': 'zm-card', toggle: drawNodes }, [
		title, E('div', { 'class': 'zm-actions' }, [ order, E('label', {}, [ failed, ' Только сбои напрямую' ]) ]), matrix
	]);
	pause.disabled = probe.disabled = true;
	pane.appendChild(E('div', { 'class': 'zm-card' }, [
		E('h3', {}, 'Маршрут до VPN-сервера'), summary,
		E('p', { 'class': 'zm-hint' }, '«Напрямую» означает подключение к VPN без WARP. В режиме «Авто» WARP подключается при сбое прямого пути. «По задержке» выбирает самый быстрый путь до того же сервера. Сам сервер выбирает Steer.'),
		E('p', { 'class': 'zm-hint' }, 'VLESS — время до первого ответа или, если ответа нет, до завершения рукопожатия. HY2 — время рукопожатия. Прочерк означает, что замера нет. На паузе режимы секций сохраняются.'),
		E('div', { 'class': 'zm-actions' }, [ probe, pause ]), alert
	]));
	pane.appendChild(groups);
	pane.appendChild(nodes);

	function button(label, fn) {
		return E('button', { type: 'button', 'class': 'cbi-button', click: fn }, label);
	}
	function select(label, options, fn) {
		return E('select', { 'aria-label': label, style: 'max-width:100%', change: fn }, Object.keys(options).map(function(k) {
			return E('option', { value: k }, options[k]);
		}));
	}
	function stamp(ts) {
		return ts > 0 ? new Date(ts * 1000).toLocaleString('ru-RU', { day: '2-digit', month: '2-digit', hour: '2-digit', minute: '2-digit' }) : 'ещё нет замера';
	}
	function value(tag, text, attrs) {
		var el = E(tag, attrs || {});
		el.textContent = text || '—';
		return el;
	}
	function latency(item, key) {
		var ms = (item.paths || {})[key];
		return value('span', ms > 0 ? ms + ' мс' : ms === 0 ? 'Сбой' : '—',
			{ 'class': ms === 0 ? 'zm-lat-bad' : latClass(ms), style: 'white-space:nowrap' });
	}
	function drawNodes() {
		if (!state) return;
		var list = (state.nodes || []).slice();
		title.textContent = 'Все узлы (' + list.length + ')';
		if (!nodes.open) return;
		if (failed.checked) list = list.filter(function(n) { return n.paths && n.paths.direct === 0; });
		list.sort(function(a, b) {
			var cmp = 0;
			if (order.value === 'direct') cmp = ((a.paths || {}).direct || Infinity) - ((b.paths || {}).direct || Infinity);
			if (order.value === 'proto') cmp = String(a.proto).localeCompare(String(b.proto));
			return cmp || String(a.name).localeCompare(String(b.name), 'ru');
		});
		matrix.textContent = '';
		if (!list.length) {
			matrix.textContent = failed.checked ? 'Нет узлов со сбоем напрямую.' : 'Ещё нет результатов проверок.';
			return;
		}
		var table = E('table', { style: 'width:100%;text-align:left' });
		table.appendChild(E('tr', {}, [ 'Узел', 'Протокол', 'Напрямую', 'WARP 1', 'WARP 2', 'WARP 3', 'Проверка' ].map(function(h) { return value('th', h); })));
		list.forEach(function(n) {
			var cells = [ value('td', n.name), value('td', n.proto) ];
			Object.keys(routes).forEach(function(k) { cells.push(E('td', {}, [ latency(n, k) ])); });
			cells.push(value('td', stamp(n.checked)));
			table.appendChild(E('tr', {}, cells));
		});
		matrix.appendChild(table);
	}
	function draw() {
		var s = state, p = s.progress || {};
		summary.textContent = '';
		summary.appendChild(badge(s.enabled ? 'zm-ok' : 'zm-off', s.enabled ? 'Включён' : 'Пауза'));
		summary.appendChild(value('span', s.busy ? 'Идёт проверка' + (p.total ? ' · ' + (p.done || 0) + ' из ' + p.total : '') : 'Обновление · ' + stamp(s.updated)));
		if (s.error) summary.appendChild(value('span', s.error, { 'class': 'zm-lat-bad' }));
		pause.textContent = s.enabled ? 'Пауза' : 'Возобновить';
		pause.disabled = saving;
		probe.disabled = saving || s.busy;
		drawNodes();
		// Avoid replacing a mode selector while the menu is open.
		if (!saving && groups.contains(document.activeElement) && document.activeElement.tagName === 'SELECT') return;
		groups.textContent = '';
		s.sections.forEach(function(sec) {
			var selector = select('Режим · ' + sec.name, modes, function() {
				selector.blur();
				send('wf_mode', sec.id + '|' + selector.value);
			});
			selector.value = sec.mode;
			selector.disabled = saving;
			var test = button('Проверить', function() { send('wf_probe', sec.id); });
			test.disabled = saving || s.busy;
			var times = Object.keys(routes).map(function(k) {
				return E('span', {}, [ routes[k] + ' ', latency(sec, k) ]);
			});
			groups.appendChild(E('div', { 'class': 'zm-card' }, [
				E('div', { 'class': 'zm-actions', style: 'margin-top:0' }, [
					value('strong', sec.name || sec.id), badge(sec.via === 'direct' ? 'zm-ok' : sec.via ? 'zm-warn' : 'zm-off', routes[sec.via] || 'Нет маршрута'),
					value('span', sec.node, { style: 'overflow-wrap:anywhere' })
				]),
				E('div', { 'class': 'zm-actions' }, [ selector, test ]),
				E('div', { 'class': 'zm-actions', style: 'display:grid;grid-template-columns:repeat(2,minmax(0,1fr))' }, times),
				value('div', [ stamp(sec.checked), sec.reason ].filter(Boolean).join(' · '), { 'class': 'zm-hint' })
			]));
		});
	}
	function rpc(action, arg) {
		return qcall(function() { return zm.steerAction(action, arg); }).then(function(r) {
			if (!r || (r.error && !(action === 'wf_status' && Array.isArray(r.sections)))) throw new Error(r && r.error || 'Нет ответа от балансировщика');
			return r;
		});
	}
	function send(action, arg) {
		if (saving) return;
		saving = true;
		clearTimeout(timer);
		alert.textContent = 'Отправляю команду…';
		draw();
		rpc(action, arg).then(function(r) {
			if (!r.ok) throw new Error('Команда не принята');
			alert.textContent = '';
		}).catch(function(e) { alert.textContent = e.message; }).then(function() {
			saving = false;
			draw();
			refresh();
		});
	}
	function refresh() {
		clearTimeout(timer);
		if (!active || !pane.isConnected || reading || saving) return;
		if (document.hidden) { timer = setTimeout(refresh, 4000); return; }
		reading = true;
		rpc('wf_status', '').then(function(s) {
			if (!Array.isArray(s.sections)) throw new Error('Нет данных о секциях');
			if (!active || saving) return;
			state = s;
			draw();
		}).catch(function(e) { summary.textContent = 'Ошибка обновления · ' + e.message; }).then(function() {
			reading = false;
			if (active && !saving) timer = setTimeout(refresh, state && state.busy ? 3000 : 15000);
		});
	}
	return function(show) {
		if (!pane.parentNode) wrap.appendChild(pane);
		if (show === active) return;
		active = show;
		clearTimeout(timer);
		if (active) timer = setTimeout(refresh, 0);
	};
})();
