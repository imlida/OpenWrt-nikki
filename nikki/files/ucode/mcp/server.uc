'use strict';

import { stdin, stdout } from 'fs';
import { cursor } from 'uci';
import { begin_call, package_versions } from '/etc/nikki/ucode/mcp/common.uc';
import { journal_rollback, journal_boot_rollback } from '/etc/nikki/ucode/mcp/journal.uc';
import { instructions, list_tools, find_tool, check_arguments, reminder } from '/etc/nikki/ucode/mcp/tools.uc';

// newest first
const PROTOCOL_VERSIONS = [ '2025-11-25', '2025-06-18', '2025-03-26', '2024-11-05' ];

// the largest request writes a profile; the router has little memory
const BODY_LIMIT = 8 * 1024 * 1024;

function rpc_result(id, result) {
	return { jsonrpc: '2.0', id: id, result: result };
}

function rpc_error(id, code, message) {
	return { jsonrpc: '2.0', id: id, error: { code: code, message: message } };
}

function initialize(params, ctx) {
	const requested = params?.protocolVersion;
	return {
		protocolVersion: index(PROTOCOL_VERSIONS, requested) >= 0 ? requested : PROTOCOL_VERSIONS[0],
		capabilities: { tools: { listChanged: false } },
		serverInfo: { name: 'nikki', title: 'Nikki', version: package_versions()['nikki'] ?? 'unknown' },
		instructions: instructions(ctx)
	};
}

function call_tool(params, ctx) {
	const tool = find_tool(params?.name, ctx);
	if (tool == null) {
		return null;
	}
	let args = params.arguments ?? {};
	let text;
	let failed = false;
	if (type(args) != 'object') {
		text = 'Error: arguments must be an object.';
		failed = true;
	} else {
		const problems = check_arguments(tool, args);
		if (length(problems)) {
			text = `Error: invalid arguments for ${tool.name}:\n- ${join('\n- ', problems)}`;
			failed = true;
		} else {
			// everything that waits shares the time budget of the call
			begin_call();
			try {
				const output = tool.handler(args, ctx);
				text = type(output) == 'string' ? output : sprintf('%.2J', output);
			} catch (e) {
				text = `Error: ${e.message}`;
				failed = true;
			}
		}
	}
	const result = { content: [ { type: 'text', text: text } ] };
	if (failed) {
		result.isError = true;
	}
	// while a rollback is counting down, no result goes without saying so
	let note = null;
	try {
		note = reminder(tool.name);
	} catch (e) {
	}
	if (note != null) {
		push(result.content, { type: 'text', text: note });
	}
	return result;
}

function handle_message(msg, ctx) {
	if (type(msg) != 'object' || msg.jsonrpc != '2.0') {
		const id = type(msg) == 'object' && index([ 'string', 'int' ], type(msg.id)) >= 0 ? msg.id : null;
		return rpc_error(id, -32600, 'Invalid Request');
	}
	const id = msg.id;
	if (msg.method == null) {
		// a response to a request of the server, which never sends any
		return null;
	}
	if (type(msg.method) != 'string') {
		return id == null ? null : rpc_error(id, -32600, 'Invalid Request');
	}
	if (id == null) {
		// notifications: initialized, cancelled, ...
		return null;
	}
	try {
		switch (msg.method) {
		case 'initialize':
			return rpc_result(id, initialize(msg.params, ctx));
		case 'ping':
			return rpc_result(id, {});
		case 'tools/list':
			return rpc_result(id, { tools: list_tools(ctx) });
		case 'tools/call':
			const result = call_tool(msg.params, ctx);
			if (result == null) {
				return rpc_error(id, -32602, `Unknown tool: ${msg.params?.name}`);
			}
			return rpc_result(id, result);
		case 'resources/list':
			return rpc_result(id, { resources: [] });
		case 'resources/templates/list':
			return rpc_result(id, { resourceTemplates: [] });
		case 'prompts/list':
			return rpc_result(id, { prompts: [] });
		case 'logging/setLevel':
			return rpc_result(id, {});
		default:
			return rpc_error(id, -32601, `Method not found: ${msg.method}`);
		}
	} catch (e) {
		return rpc_error(id, -32603, `Internal error: ${e.message}`);
	}
}

// Handle a parsed JSON-RPC message or batch. Returns the response, or null when there is none.
export function handle(msg, ctx) {
	if (type(msg) == 'array') {
		if (!length(msg)) {
			return rpc_error(null, -32600, 'Invalid Request');
		}
		const responses = filter(map(msg, (x) => handle_message(x, ctx)), (x) => x != null);
		return length(responses) ? responses : null;
	}
	return handle_message(msg, ctx);
};

function settings() {
	const uci = cursor();
	return {
		enabled: uci.get('nikki', 'mcp', 'enabled') == '1',
		read_only: uci.get('nikki', 'mcp', 'read_only') == '1',
		secrets: uci.get('nikki', 'mcp', 'allow_secrets') == '1',
		token: uci.get('nikki', 'mcp', 'token') ?? ''
	};
}

// Undo the unconfirmed changes: `nikki-mcp --rollback <id> <reason>`, started by the server itself.
export function rollback(id, reason) {
	journal_rollback(id, reason);
};

// Undo the changes that were not confirmed before the router restarted: `nikki-mcp --boot-rollback`,
// started by the init script at boot.
export function boot_rollback() {
	journal_boot_rollback();
};

// stdio transport: one JSON-RPC message per line, e.g. `ssh root@openwrt /usr/bin/nikki-mcp`
export function serve_stdio(options) {
	const config = settings();
	const ctx = { transport: 'stdio', read_only: options.read_only || config.read_only, secrets: config.secrets };
	for (let line = stdin.read('line'); line != null && line != ''; line = stdin.read('line')) {
		line = trim(line);
		if (line == '') {
			continue;
		}
		let response;
		try {
			response = handle(json(line), ctx);
		} catch (e) {
			response = rpc_error(null, -32700, `Parse error: ${e.message}`);
		}
		if (response != null) {
			stdout.write(sprintf('%J\n', response));
			stdout.flush();
		}
	}
};

// Streamable HTTP transport as a CGI program of uhttpd: /cgi-bin/nikki-mcp

const STATUS_TEXT = {
	'200': 'OK',
	'202': 'Accepted',
	'400': 'Bad Request',
	'401': 'Unauthorized',
	'403': 'Forbidden',
	'405': 'Method Not Allowed',
	'413': 'Content Too Large'
};

function reply(status, body, headers) {
	let out = `Status: ${status} ${STATUS_TEXT[status]}\r\nCache-Control: no-store\r\n`;
	for (let name in headers ?? {}) {
		out += `${name}: ${headers[name]}\r\n`;
	}
	if (body != null) {
		out += 'Content-Type: application/json\r\n\r\n';
		out += sprintf('%J', body);
	} else {
		out += '\r\n';
	}
	stdout.write(out);
	stdout.flush();
}

function refuse(status, message, headers) {
	reply(status, rpc_error(null, -32000, message), headers);
}

function safe_equal(a, b) {
	if (type(a) != 'string' || type(b) != 'string' || length(a) == 0) {
		return false;
	}
	let diff = length(a) == length(b) ? 0 : 1;
	for (let i = 0; i < length(b); i++) {
		diff = diff | ((ord(a, i % length(a)) ?? 0) ^ ord(b, i));
	}
	return diff == 0;
}

function origin_allowed() {
	const origin = getenv('HTTP_ORIGIN');
	if (origin == null || origin == '') {
		return true;
	}
	const m = match(origin, /^[A-Za-z][A-Za-z0-9+.-]*:\/\/([^\/]+)$/);
	return m != null && lc(m[1]) == lc(getenv('HTTP_HOST') ?? '');
}

// The body as announced by Content-Length; null when it is too large, which is known before
// reading it in most cases.
function read_body() {
	const announced = getenv('CONTENT_LENGTH');
	if (announced != null && announced != '' && (!match(announced, /^[0-9]+$/) || int(announced) > BODY_LIMIT)) {
		return null;
	}
	const chunks = [];
	let size = 0;
	for (let chunk = stdin.read(65536); chunk != null && chunk != ''; chunk = stdin.read(65536)) {
		size += length(chunk);
		if (size > BODY_LIMIT) {
			return null;
		}
		push(chunks, chunk);
	}
	return join('', chunks);
}

export function serve_cgi() {
	const config = settings();
	if (!config.enabled) {
		return refuse(403, 'The MCP endpoint of Nikki is disabled. Enable it in LuCI: Services > Nikki > App Config > MCP Config.');
	}
	if (length(config.token) < 16) {
		return refuse(403, 'The MCP endpoint of Nikki has no token of at least 16 characters. Set one in LuCI: Services > Nikki > App Config > MCP Config.');
	}
	if (!origin_allowed()) {
		return refuse(403, 'Origin not allowed.');
	}
	const auth = match(getenv('HTTP_AUTHORIZATION') ?? '', /^[Bb]earer[ \t]+([^ \t]+)[ \t]*$/);
	if (auth == null || !safe_equal(auth[1], config.token)) {
		return refuse(401, 'Missing or invalid token: send the header "Authorization: Bearer <token>".', { 'WWW-Authenticate': 'Bearer realm="nikki-mcp"' });
	}
	if (getenv('REQUEST_METHOD') != 'POST') {
		return refuse(405, 'This MCP endpoint only accepts POST requests.', { Allow: 'POST' });
	}
	const body = read_body();
	if (body == null) {
		return refuse(413, 'Request body too large.');
	}
	let msg;
	try {
		msg = json(body);
	} catch (e) {
		return reply(400, rpc_error(null, -32700, `Parse error: ${e.message}`));
	}
	const response = handle(msg, { transport: 'http', read_only: config.read_only, secrets: config.secrets });
	if (response == null) {
		return reply(202, null);
	}
	return reply(200, response);
};
