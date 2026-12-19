'use strict';

// Schema of /etc/config/nikki as exposed to AI assistants by the MCP server.
// Keep it in sync with nikki.conf, mixin.uc, hijack.ut and the LuCI views:
// .github/scripts/check-mcp-schema.py compares them (one option per line, please).

export const HIDDEN = '<hidden>';

const UNSET_KEEPS = 'Every option here is optional: unset (null) keeps the value of the profile.';

export const TYPES = {
	config: {
		named: 'config',
		title: 'App config',
		description: 'General switches of the service.',
		options: {
			enabled: { type: 'bool', description: 'Master switch. When false, starting the service does nothing.' },
			profile: { type: 'string', format: 'profile', description: 'Profile to run: "file:<file name in /etc/nikki/profiles>" or "subscription:<subscription name>".' },
			start_delay: { type: 'uint', description: 'Seconds to wait before starting at boot.' },
			scheduled_restart: { type: 'bool', description: 'Restart the service on the schedule in scheduled_restart_cron.' },
			scheduled_restart_cron: { type: 'string', format: 'cron', description: 'Cron expression (5 fields) of the scheduled restart, e.g. "0 3 * * *".' },
			scheduled_subscription_update: { type: 'bool', description: 'Update all subscriptions on the schedule in scheduled_subscription_update_cron; the service reloads when the subscription in use changed.' },
			scheduled_subscription_update_cron: { type: 'string', format: 'cron', description: 'Cron expression (5 fields) of the scheduled subscription update, e.g. "0 4 * * *".' },
			test_profile: { type: 'bool', description: 'Test the generated profile with the core before starting and refuse to start when the test fails.' },
			core_only: { type: 'bool', description: 'Only run the core with the selected profile as-is: no mixin and no transparent proxy.' }
		}
	},
	procd: {
		named: 'procd',
		title: 'procd config',
		description: 'How procd runs the core process. Unset limits mean unlimited (or the system default).',
		options: {
			fast_reload: { type: 'bool', description: 'On reload, send SIGHUP to the core instead of restarting it when only the profile changed.' },
			rlimit_nproc_soft: { type: 'uint', description: 'Soft limit of the number of processes.' },
			rlimit_nproc_hard: { type: 'uint', description: 'Hard limit of the number of processes.' },
			rlimit_address_space_soft: { type: 'uint', description: 'Soft limit of the address space size in bytes.' },
			rlimit_address_space_hard: { type: 'uint', description: 'Hard limit of the address space size in bytes.' },
			rlimit_data_soft: { type: 'uint', description: 'Soft limit of the heap size in bytes.' },
			rlimit_data_hard: { type: 'uint', description: 'Hard limit of the heap size in bytes.' },
			rlimit_stack_soft: { type: 'uint', description: 'Soft limit of the stack size in bytes.' },
			rlimit_stack_hard: { type: 'uint', description: 'Hard limit of the stack size in bytes.' },
			rlimit_nofile_soft: { type: 'uint', description: 'Soft limit of the number of open files.' },
			rlimit_nofile_hard: { type: 'uint', description: 'Hard limit of the number of open files.' },
			env_go_max_procs: { type: 'uint', description: 'GOMAXPROCS of the core.' },
			env_go_mem_limit: { type: 'uint', description: 'GOMEMLIMIT of the core in bytes.' },
			env_safe_paths: { type: 'string', format: 'safe_paths', description: 'SAFE_PATHS of the core: extra directories it may access, separated by ":".' },
			env_disable_loopback_detector: { type: 'bool', description: 'Set DISABLE_LOOPBACK_DETECTOR for the core.' },
			env_disable_quic_go_gso: { type: 'bool', description: 'Disable GSO of quic-go (QUIC_GO_DISABLE_GSO).' },
			env_disable_quic_go_ecn: { type: 'bool', description: 'Disable ECN of quic-go (QUIC_GO_DISABLE_ECN).' },
			env_skip_system_ipv6_check: { type: 'bool', description: 'Set SKIP_SYSTEM_IPV6_CHECK for the core.' }
		}
	},
	mcp: {
		named: 'mcp',
		readonly: true,
		title: 'MCP config',
		description: 'Settings of this MCP server. They can only be changed in LuCI or with the uci command.',
		options: {
			enabled: { type: 'bool', description: 'Expose the MCP server over HTTP at /cgi-bin/nikki-mcp.' },
			read_only: { type: 'bool', description: 'Only provide tools that do not change the configuration or the service state.' },
			allow_secrets: { type: 'bool', description: 'Let the assistant read secrets: subscription URLs, passwords and the credentials in profile files. They are hidden otherwise.' },
			confirm_timeout: { type: 'uint', description: 'Seconds after which applied changes are rolled back unless confirm_changes was called (default 180, at least 30); 0 turns the automatic rollback off.' },
			token: { type: 'string', secret: true, description: 'Bearer token required by the HTTP endpoint.' }
		}
	},
	subscription: {
		list: true,
		named_items: true,
		title: 'Subscriptions',
		description: 'Profiles downloaded from a URL to /etc/nikki/subscriptions/<name>.yaml. Each subscription is a named section; select one with config.profile = "subscription:<name>".',
		options: {
			url: { type: 'string', format: 'url', required: true, secret: true, description: 'Subscription URL.' },
			info_url: { type: 'string', format: 'url', secret: true, description: 'Optional URL to fetch the usage info (subscription-userinfo header) from, when the subscription URL does not return it.' },
			user_agent: { type: 'string', default: 'clash', examples: [ 'clash', 'clash.meta', 'mihomo' ], description: 'User-Agent used to download; providers return a mihomo/clash profile for "clash" or "mihomo".' },
			prefer: { type: 'enum', values: [ 'remote', 'local' ], default: 'remote', description: 'remote: download again on every start; local: use the downloaded file and only download when it is missing.' },
			expire: { type: 'string', readonly: true, description: 'Expiry time reported by the provider.' },
			upload: { type: 'string', readonly: true, description: 'Uploaded traffic reported by the provider.' },
			download: { type: 'string', readonly: true, description: 'Downloaded traffic reported by the provider.' },
			total: { type: 'string', readonly: true, description: 'Traffic quota reported by the provider.' },
			used: { type: 'string', readonly: true, description: 'Used traffic.' },
			available: { type: 'string', readonly: true, description: 'Remaining traffic.' },
			update: { type: 'string', readonly: true, description: 'Time of the last successful update.' },
			success: { type: 'bool', readonly: true, description: 'Whether the last update succeeded.' }
		}
	},
	subscription_header: {
		list: true,
		title: 'Subscription headers',
		description: 'Extra HTTP request headers sent when downloading a subscription.',
		options: {
			subscription: { type: 'string', format: 'subscription', required: true, description: 'Name of the subscription the header belongs to.' },
			name: { type: 'string', format: 'header_name', required: true, description: 'Header name.' },
			value: { type: 'string', required: true, secret: true, description: 'Header value.' },
			for_info: { type: 'bool', default: true, description: 'Send it when fetching the usage info.' },
			for_content: { type: 'bool', default: true, description: 'Send it when downloading the profile.' }
		}
	},
	mixin: {
		named: 'mixin',
		title: 'Mixin options',
		description: `Options merged into the selected profile to produce the running profile /etc/nikki/run/config.yaml (ignored when config.core_only is true). ${UNSET_KEEPS} The key of each option in the mihomo profile is given in brackets.`,
		options: {
			log_level: { type: 'enum', values: [ 'silent', 'error', 'warning', 'info', 'debug' ], description: 'Core log level (log-level).' },
			mode: { type: 'enum', values: [ 'rule', 'global', 'direct' ], description: 'Routing mode (mode): rule = follow the rules, global = send everything to the GLOBAL group, direct = connect directly.' },
			match_process: { type: 'enum', values: [ 'off', 'strict', 'always' ], description: 'Process matching for PROCESS-NAME rules (find-process-mode).' },
			outbound_interface: { type: 'string', format: 'network', description: 'OpenWrt network (e.g. "wan") whose device outbound connections are bound to (interface-name).' },
			ipv6: { type: 'bool', description: 'Allow IPv6 in the core (ipv6).' },
			unify_delay: { type: 'bool', description: 'Exclude handshakes from latency tests (unified-delay).' },
			tcp_concurrent: { type: 'bool', description: 'Dial all resolved IPs concurrently and use the fastest (tcp-concurrent).' },
			disable_tcp_keep_alive: { type: 'bool', description: 'Disable TCP keep-alive (disable-keep-alive).' },
			tcp_keep_alive_idle: { type: 'uint', description: 'TCP keep-alive idle time in seconds (keep-alive-idle).' },
			tcp_keep_alive_interval: { type: 'uint', description: 'TCP keep-alive interval in seconds (keep-alive-interval).' },
			ui_path: { type: 'string', description: 'Dashboard directory, relative to /etc/nikki/run (external-ui).' },
			ui_name: { type: 'string', description: 'Dashboard sub-directory name (external-ui-name).' },
			ui_url: { type: 'string', format: 'url', examples: [ 'https://github.com/Zephyruso/zashboard/archive/refs/heads/gh-pages.zip', 'https://github.com/MetaCubeX/metacubexd/archive/refs/heads/gh-pages.zip' ], description: 'Download URL of the dashboard zip (external-ui-url).' },
			api_listen: { type: 'string', format: 'ipaddrport', description: 'Listen address of the core REST API and dashboard (external-controller), e.g. "[::]:9090". The runtime tools of this MCP server need it.' },
			api_tls_listen: { type: 'string', format: 'ipaddrport', description: 'HTTPS listen address of the API (external-controller-tls); needs api_tls_cert and api_tls_key.' },
			api_tls_cert: { type: 'string', description: 'Certificate file of the HTTPS API (tls.certificate).' },
			api_tls_key: { type: 'string', description: 'Private key file of the HTTPS API (tls.private-key).' },
			api_tls_ech_key: { type: 'string', description: 'ECH key of the HTTPS API (tls.ech-key).' },
			api_secret: { type: 'string', secret: true, description: 'Secret of the API (secret); dashboards log in with it.' },
			selection_cache: { type: 'bool', description: 'Remember the selected proxy of each group across restarts (profile.store-selected).' },
			allow_lan: { type: 'bool', description: 'Let other devices use the HTTP/SOCKS/mixed ports (allow-lan).' },
			http_port: { type: 'port', description: 'HTTP proxy port (port).' },
			socks_port: { type: 'port', description: 'SOCKS5 proxy port (socks-port).' },
			mixed_port: { type: 'port', description: 'HTTP and SOCKS5 mixed port (mixed-port).' },
			redir_port: { type: 'port', description: 'Redirect inbound port (redir-port); needed when proxy.tcp_mode is redirect.' },
			tproxy_port: { type: 'port', description: 'TPROXY inbound port (tproxy-port); needed when proxy.tcp_mode or proxy.udp_mode is tproxy.' },
			authentication: { type: 'bool', description: 'Replace the authentication of the profile with the enabled `authentication` sections.' },
			tun_enabled: { type: 'bool', description: 'Enable the TUN inbound (tun.enable); needed when proxy.tcp_mode or proxy.udp_mode is tun.' },
			tun_device: { type: 'string', format: 'ifname', description: 'TUN device name (tun.device).' },
			tun_stack: { type: 'enum', values: [ 'system', 'gvisor', 'mixed', 'mips' ], description: 'TUN network stack (tun.stack).' },
			tun_mtu: { type: 'uint', description: 'TUN MTU (tun.mtu).' },
			tun_gso: { type: 'bool', description: 'Enable GSO on TUN (tun.gso).' },
			tun_gso_max_size: { type: 'uint', description: 'Maximum GSO packet size (tun.gso-max-size).' },
			tun_dns_hijack: { type: 'bool', description: 'Replace tun.dns-hijack with tun_dns_hijacks.' },
			tun_dns_hijacks: { type: 'list', gate: 'tun_dns_hijack', examples: [ 'tcp://any:53', 'udp://any:53' ], description: 'DNS hijack targets of TUN (tun.dns-hijack); used when tun_dns_hijack is true.' },
			dns_enabled: { type: 'bool', description: 'Enable the DNS server of the core (dns.enable); needed for DNS hijack.' },
			dns_cache_algorithm: { type: 'enum', values: [ 'lru', 'arc' ], description: 'DNS cache algorithm (dns.cache-algorithm).' },
			dns_listen: { type: 'string', format: 'ipaddrport', description: 'DNS server listen address (dns.listen), e.g. "[::]:1053"; needed for DNS hijack.' },
			dns_ipv6: { type: 'bool', description: 'Answer AAAA queries (dns.ipv6).' },
			dns_mode: { type: 'enum', values: [ 'fake-ip', 'redir-host' ], description: 'DNS mode (dns.enhanced-mode).' },
			fake_ip_range: { type: 'string', format: 'cidr4', description: 'Fake-IP IPv4 range (dns.fake-ip-range), e.g. "198.18.0.1/16".' },
			fake_ip6_range: { type: 'string', format: 'cidr6', description: 'Fake-IP IPv6 range (dns.fake-ip-range6).' },
			fake_ip_ttl: { type: 'uint', description: 'TTL of fake-ip answers (dns.fake-ip-ttl).' },
			fake_ip_filter: { type: 'bool', description: 'Replace dns.fake-ip-filter with fake_ip_filters.' },
			fake_ip_filters: { type: 'list', gate: 'fake_ip_filter', examples: [ '+.lan', '+.local', 'geosite:cn', 'rule-set:name' ], description: 'Fake-IP filter (dns.fake-ip-filter): in blacklist mode these domains get real IPs; used when fake_ip_filter is true.' },
			fake_ip_filter_mode: { type: 'enum', values: [ 'blacklist', 'whitelist', 'rule' ], description: 'How the fake-ip filter is applied (dns.fake-ip-filter-mode).' },
			fake_ip_cache: { type: 'bool', description: 'Keep the fake-ip mapping across restarts (profile.store-fake-ip).' },
			dns_respect_rules: { type: 'bool', description: 'Send DNS queries through the proxy chosen by the rules (dns.respect-rules); needs a proxy-server-nameserver.' },
			dns_doh_prefer_http3: { type: 'bool', description: 'Prefer HTTP/3 for DoH (dns.prefer-h3).' },
			dns_system_hosts: { type: 'bool', description: 'Use the hosts file of the system (dns.use-system-hosts).' },
			dns_hosts: { type: 'bool', description: 'Use the hosts of the profile (dns.use-hosts).' },
			hosts: { type: 'bool', description: 'Replace the hosts of the profile with the enabled `hosts` sections.' },
			dns_nameserver: { type: 'bool', description: 'Replace dns.default-nameserver, proxy-server-nameserver, direct-nameserver, nameserver and fallback with the enabled `nameserver` sections.' },
			dns_proxy_server_nameserver_policy: { type: 'bool', description: 'Replace dns.proxy-server-nameserver-policy with the enabled `proxy_server_nameserver_policy` sections.' },
			dns_direct_nameserver_follow_policy: { type: 'bool', description: 'Let direct-nameserver follow nameserver-policy (dns.direct-nameserver-follow-policy).' },
			dns_nameserver_policy: { type: 'bool', description: 'Replace dns.nameserver-policy with the enabled `nameserver_policy` sections.' },
			sniffer: { type: 'bool', description: 'Enable the domain sniffer (sniffer.enable).' },
			sniffer_sniff_dns_mapping: { type: 'bool', description: 'Also sniff connections whose domain is known from the DNS mapping (sniffer.force-dns-mapping).' },
			sniffer_sniff_pure_ip: { type: 'bool', description: 'Sniff connections to IPs without a DNS mapping (sniffer.parse-pure-ip).' },
			sniffer_force_domain_name: { type: 'bool', description: 'Replace sniffer.force-domain with sniffer_force_domain_names.' },
			sniffer_force_domain_names: { type: 'list', gate: 'sniffer_force_domain_name', description: 'Domains that are always sniffed (sniffer.force-domain); used when sniffer_force_domain_name is true.' },
			sniffer_ignore_domain_name: { type: 'bool', description: 'Replace sniffer.skip-domain with sniffer_ignore_domain_names.' },
			sniffer_ignore_domain_names: { type: 'list', gate: 'sniffer_ignore_domain_name', description: 'Domains that are never sniffed (sniffer.skip-domain); used when sniffer_ignore_domain_name is true.' },
			sniffer_sniff: { type: 'bool', description: 'Replace sniffer.sniff with the enabled `sniff` sections.' },
			rule_provider: { type: 'bool', description: 'Add the enabled `rule_provider` sections to the rule-providers of the profile.' },
			rule: { type: 'bool', description: 'Insert the enabled `rule` sections before the rules of the profile.' },
			geoip_format: { type: 'enum', values: [ 'dat', 'mmdb' ], description: 'GeoIP database format (geodata-mode).' },
			geodata_loader: { type: 'enum', values: [ 'standard', 'memconservative' ], description: 'GeoData loader (geodata-loader); memconservative needs less memory.' },
			geosite_url: { type: 'string', format: 'url', description: 'Download URL of GeoSite (geox-url.geosite).' },
			geoip_mmdb_url: { type: 'string', format: 'url', description: 'Download URL of GeoIP in MMDB format (geox-url.mmdb).' },
			geoip_dat_url: { type: 'string', format: 'url', description: 'Download URL of GeoIP in DAT format (geox-url.geoip).' },
			geoip_asn_url: { type: 'string', format: 'url', description: 'Download URL of the ASN database (geox-url.asn).' },
			geox_auto_update: { type: 'bool', description: 'Update the GeoX files automatically (geo-auto-update).' },
			geox_update_interval: { type: 'uint', description: 'GeoX update interval in hours (geo-update-interval).' },
			mixin_file_content: { type: 'bool', description: 'Also merge /etc/nikki/mixin.yaml (with lower priority than these options). It accepts any profile keys plus nikki-proxies, nikki-proxy-groups and nikki-rules, which are prepended to proxies, proxy-groups and rules.' }
		}
	},
	authentication: {
		list: true,
		gate: 'mixin.authentication',
		title: 'Authentications',
		description: 'Username and password of the HTTP/SOCKS/mixed proxy ports (authentication).',
		options: {
			enabled: { type: 'bool', default: true, required: true, description: 'Whether this entry is used.' },
			username: { type: 'string', format: 'credential', required: true, description: 'Username.' },
			password: { type: 'string', format: 'credential', required: true, secret: true, description: 'Password.' }
		}
	},
	hosts: {
		list: true,
		gate: 'mixin.hosts',
		title: 'Hosts',
		description: 'Static DNS records (hosts).',
		options: {
			enabled: { type: 'bool', default: true, required: true, description: 'Whether this entry is used.' },
			domain_name: { type: 'string', required: true, unique: true, description: 'Domain name, wildcards like "*.example.com" or "+.example.com" are allowed.' },
			ip: { type: 'list', required: true, description: 'IP addresses (or another domain) returned for it.' }
		}
	},
	nameserver: {
		list: true,
		gate: 'mixin.dns_nameserver',
		title: 'Nameservers',
		description: 'Upstream DNS servers, grouped by usage.',
		options: {
			enabled: { type: 'bool', default: true, required: true, description: 'Whether this entry is used.' },
			type: { type: 'enum', values: [ 'default-nameserver', 'proxy-server-nameserver', 'direct-nameserver', 'nameserver', 'fallback' ], required: true, description: 'default-nameserver: plain IPs used to resolve the other DNS servers; proxy-server-nameserver: resolves proxy server domains; direct-nameserver: used for DIRECT connections; nameserver: default upstream; fallback: used when the result of nameserver looks polluted.' },
			nameserver: { type: 'list', required: true, examples: [ '223.5.5.5', 'https://223.5.5.5/dns-query', 'tls://1.1.1.1', 'system', 'dhcp://wan' ], description: 'DNS servers.' }
		}
	},
	proxy_server_nameserver_policy: {
		list: true,
		gate: 'mixin.dns_proxy_server_nameserver_policy',
		title: 'Proxy server nameserver policies',
		description: 'DNS servers used to resolve the domains of proxy servers that match (dns.proxy-server-nameserver-policy).',
		options: {
			enabled: { type: 'bool', default: true, required: true, description: 'Whether this entry is used.' },
			matcher: { type: 'string', required: true, unique: true, description: 'Domain matcher, e.g. "+.example.com", "geosite:cn" or "rule-set:name".' },
			nameserver: { type: 'list', required: true, description: 'DNS servers for the matched domains.' }
		}
	},
	nameserver_policy: {
		list: true,
		gate: 'mixin.dns_nameserver_policy',
		title: 'Nameserver policies',
		description: 'DNS servers used for the domains that match (dns.nameserver-policy). Evaluated in order.',
		options: {
			enabled: { type: 'bool', default: true, required: true, description: 'Whether this entry is used.' },
			matcher: { type: 'string', required: true, unique: true, description: 'Domain matcher, e.g. "geosite:cn,private", "+.example.com" or "rule-set:name".' },
			nameserver: { type: 'list', required: true, description: 'DNS servers for the matched domains.' }
		}
	},
	sniff: {
		list: true,
		addable: false,
		gate: 'mixin.sniffer_sniff',
		title: 'Sniff by protocol',
		description: 'Ports sniffed for each protocol (sniffer.sniff). There is one fixed entry per protocol; they cannot be added or deleted.',
		options: {
			enabled: { type: 'bool', required: true, description: 'Whether this protocol is sniffed.' },
			protocol: { type: 'enum', values: [ 'HTTP', 'TLS', 'QUIC' ], readonly: true, description: 'Protocol.' },
			port: { type: 'list', item: 'portrange', description: 'Ports or port ranges, e.g. "443" or "8000-9000".' },
			overwrite_destination: { type: 'bool', description: 'Use the sniffed domain as the destination of the connection (override-destination).' }
		}
	},
	rule_provider: {
		list: true,
		gate: 'mixin.rule_provider',
		title: 'Rule providers',
		description: 'Rule sets that rules can reference with "RULE-SET,<name>,<target>" (rule-providers).',
		options: {
			enabled: { type: 'bool', default: true, required: true, description: 'Whether this entry is used.' },
			name: { type: 'string', format: 'provider_name', required: true, unique: true, description: 'Name of the rule set.' },
			type: { type: 'enum', values: [ 'http', 'file' ], default: 'http', required: true, description: 'http: download from url; file: read file_path.' },
			url: { type: 'string', format: 'url', depends: { type: 'http' }, description: 'Download URL (type http).' },
			node: { type: 'string', default: 'DIRECT', depends: { type: 'http' }, description: 'Proxy or group used to download it (type http).' },
			file_size_limit: { type: 'uint', default: 0, depends: { type: 'http' }, description: 'Maximum download size in bytes, 0 = unlimited (type http).' },
			file_path: { type: 'string', format: 'rule_provider_file', depends: { type: 'file' }, description: 'File of the rule set (type file), a path under /etc/nikki/run/providers/rule.' },
			file_format: { type: 'enum', values: [ 'mrs', 'yaml', 'text' ], default: 'yaml', description: 'Format of the rule set.' },
			behavior: { type: 'enum', values: [ 'classical', 'domain', 'ipcidr' ], default: 'classical', required: true, description: 'Content type of the rule set (mrs only supports domain and ipcidr).' },
			update_interval: { type: 'uint', default: 0, depends: { type: 'http' }, description: 'Update interval in seconds, 0 = never (type http).' }
		},
		check: function(values) {
			if (values.type == 'http' && !values.url) {
				return 'url is required when type is http';
			}
			if (values.type == 'file' && !values.file_path) {
				return 'file_path is required when type is file';
			}
			if (values.file_format == 'mrs' && values.behavior == 'classical') {
				return 'behavior must be domain or ipcidr when file_format is mrs';
			}
			return null;
		}
	},
	rule: {
		list: true,
		gate: 'mixin.rule',
		title: 'Rules',
		description: 'Rules inserted before the rules of the profile, as "<type>,<matcher>,<node>[,no-resolve]". All rules are evaluated in order and the first match wins.',
		options: {
			enabled: { type: 'bool', default: true, required: true, description: 'Whether this rule is used.' },
			type: { type: 'string', format: 'rule_type', required: true, examples: [ 'DOMAIN', 'DOMAIN-SUFFIX', 'DOMAIN-KEYWORD', 'DOMAIN-WILDCARD', 'DOMAIN-REGEX', 'GEOSITE', 'IP-CIDR', 'IP-CIDR6', 'GEOIP', 'IP-ASN', 'SRC-IP-CIDR', 'DST-PORT', 'SRC-PORT', 'PROCESS-NAME', 'NETWORK', 'RULE-SET', 'AND', 'OR', 'NOT', 'MATCH' ], description: 'Rule type (upper case).' },
			matcher: { type: 'string', description: 'Value to match, e.g. "google.com", "geolocation-!cn", "192.168.1.0/24", "443" or a rule provider name for RULE-SET. Not used by MATCH.' },
			node: { type: 'string', required: true, description: 'Target: a proxy or group name of the profile (see get_proxies), or DIRECT, REJECT, REJECT-DROP, GLOBAL.' },
			no_resolve: { type: 'bool', description: 'Append "no-resolve" so domains are not resolved to match IP rules (IP-CIDR, GEOIP, IP-ASN, ...).' }
		},
		check: function(values) {
			if (values.type != 'MATCH' && !values.matcher) {
				return 'matcher is required unless type is MATCH';
			}
			return null;
		}
	},
	proxy: {
		named: 'proxy',
		title: 'Proxy config',
		description: 'Transparent proxy of the router and LAN clients through nftables (ignored when config.core_only is true).',
		options: {
			enabled: { type: 'bool', description: 'Enable the transparent proxy. When false, only the core runs.' },
			tcp_mode: { type: 'enum', values: [ 'redirect', 'tproxy', 'tun' ], description: 'How TCP is sent to the core; unset disables the transparent proxy of TCP. redirect needs mixin.redir_port, tproxy needs mixin.tproxy_port, tun needs mixin.tun_enabled.' },
			udp_mode: { type: 'enum', values: [ 'tproxy', 'tun' ], description: 'How UDP is sent to the core; unset disables the transparent proxy of UDP.' },
			ipv4_dns_hijack: { type: 'bool', description: 'Redirect IPv4 DNS queries (port 53) to the DNS server of the core; needs mixin.dns_enabled and mixin.dns_listen.' },
			ipv6_dns_hijack: { type: 'bool', description: 'Redirect IPv6 DNS queries (port 53) to the DNS server of the core.' },
			ipv4_proxy: { type: 'bool', description: 'Proxy IPv4 traffic.' },
			ipv6_proxy: { type: 'bool', description: 'Proxy IPv6 traffic.' },
			fake_ip_ping_hijack: { type: 'bool', description: 'Answer pings to fake-ip addresses.' },
			router_proxy: { type: 'bool', description: 'Proxy the traffic of the router itself, filtered by the `router_access_control` sections.' },
			lan_proxy: { type: 'bool', description: 'Proxy the traffic of LAN clients arriving on lan_inbound_interface, filtered by the `lan_access_control` sections.' },
			lan_inbound_interface: { type: 'list', item: 'network', description: 'OpenWrt networks (e.g. "lan") whose clients are proxied.' },
			bypass_china_mainland_ip: { type: 'bool', description: 'Do not proxy traffic to mainland China IPv4 addresses.' },
			bypass_china_mainland_ip6: { type: 'bool', description: 'Do not proxy traffic to mainland China IPv6 addresses.' },
			proxy_tcp_dport: { type: 'string', format: 'ports', examples: [ '0-65535', '21 22 80 110 143 194 443 465 853 993 995 8080 8443' ], description: 'Destination TCP ports to proxy: ports or ranges separated by spaces; "0-65535" means all.' },
			proxy_udp_dport: { type: 'string', format: 'ports', examples: [ '0-65535', '123 443 8443' ], description: 'Destination UDP ports to proxy: ports or ranges separated by spaces; "0-65535" means all.' },
			bypass_dscp: { type: 'list', item: 'dscp', description: 'DSCP values (0-63) that are not proxied.' },
			bypass_fwmark: { type: 'list', item: 'fwmark', description: 'Firewall marks ("mark" or "mark/mask") that are not proxied.' },
			reserved_ip: { type: 'list', item: 'ip4addr', description: 'IPv4 destinations that are never proxied (private and reserved ranges).' },
			reserved_ip6: { type: 'list', item: 'ip6addr', description: 'IPv6 destinations that are never proxied.' },
			tun_timeout: { type: 'uint', description: 'Seconds to wait for the TUN device on start.' },
			tun_interval: { type: 'uint', description: 'Interval in seconds to check the TUN device while waiting.' }
		}
	},
	router_access_control: {
		list: true,
		gate: 'proxy.router_proxy',
		title: 'Router access control',
		description: 'Which traffic of the router itself is proxied. Evaluated in order and the first matching entry decides. An entry without user, group and cgroup matches all traffic.',
		options: {
			enabled: { type: 'bool', default: true, required: true, description: 'Whether this entry is used.' },
			user: { type: 'list', item: 'identifier', description: 'Match processes running as these users.' },
			group: { type: 'list', item: 'identifier', description: 'Match processes running as these groups.' },
			cgroup: { type: 'list', item: 'cgroup', description: 'Match processes in these cgroups (v2), e.g. "services/dnsmasq".' },
			dns: { type: 'bool', required: true, description: 'true: hijack its DNS queries to the core; false: leave its DNS queries alone.' },
			proxy: { type: 'bool', required: true, description: 'true: send its traffic to the core; false: bypass the core.' }
		}
	},
	lan_access_control: {
		list: true,
		gate: 'proxy.lan_proxy',
		title: 'LAN access control',
		description: 'Which LAN clients are proxied. Evaluated in order and the first matching entry decides. An entry without ip, ip6 and mac matches all clients, so put specific entries before it.',
		options: {
			enabled: { type: 'bool', default: true, required: true, description: 'Whether this entry is used.' },
			ip: { type: 'list', item: 'ip4addr', description: 'Source IPv4 addresses or CIDRs.' },
			ip6: { type: 'list', item: 'ip6addr', description: 'Source IPv6 addresses or CIDRs.' },
			mac: { type: 'list', item: 'macaddr', description: 'Source MAC addresses.' },
			dns: { type: 'bool', required: true, description: 'true: hijack its DNS queries to the core; false: leave its DNS queries alone.' },
			proxy: { type: 'bool', required: true, description: 'true: send its traffic to the core; false: bypass the core.' }
		}
	},
	log: {
		named: 'log',
		title: 'Log config',
		description: 'Housekeeping of /var/log/nikki/app.log and core.log.',
		options: {
			clear_at_stop: { type: 'bool', description: 'Clear the logs when the service stops.' },
			scheduled_clear: { type: 'bool', description: 'Periodically clear logs that exceed the size limit.' },
			scheduled_clear_cron: { type: 'string', format: 'cron', description: 'Cron expression (5 fields) of the size check.' },
			scheduled_clear_size_limit: { type: 'uint', description: 'Size limit of each log.' },
			scheduled_clear_size_limit_unit: { type: 'enum', values: [ 'KB', 'MB', 'GB' ], description: 'Unit of the size limit.' }
		}
	},
	core: {
		named: 'core',
		title: 'Core config (advanced)',
		description: 'Names of the `listeners` entries of the profile used as inbounds when the profile has no redir-port, tproxy-port or tun.',
		options: {
			redirect_listener_name: { type: 'string', description: 'Name of the redir listener.' },
			tproxy_listener_name: { type: 'string', description: 'Name of the tproxy listener.' },
			tun_listener_name: { type: 'string', description: 'Name of the tun listener.' }
		}
	},
	routing: {
		named: 'routing',
		title: 'Routing config (advanced)',
		description: 'Marks, policy routing rules and tables used by the transparent proxy. Only change them to resolve conflicts with other services.',
		options: {
			tproxy_fw_mark: { type: 'string', format: 'number', description: 'Firewall mark of TPROXY traffic.' },
			tproxy_fw_mask: { type: 'string', format: 'number', description: 'Mask of the TPROXY mark.' },
			tun_fw_mark: { type: 'string', format: 'number', description: 'Firewall mark of TUN traffic.' },
			tun_fw_mask: { type: 'string', format: 'number', description: 'Mask of the TUN mark.' },
			tproxy_rule_pref: { type: 'uint', description: 'Priority of the TPROXY ip rule.' },
			tun_rule_pref: { type: 'uint', description: 'Priority of the TUN ip rule.' },
			tproxy_route_table: { type: 'uint', description: 'Routing table of TPROXY.' },
			tun_route_table: { type: 'uint', description: 'Routing table of TUN.' },
			cgroup_id: { type: 'string', format: 'number', description: 'net_cls class id of the core (cgroup v1 only).' },
			cgroup_name: { type: 'string', format: 'identifier', description: 'cgroup name of the core (cgroup v1 only).' },
			dummy_device: { type: 'string', format: 'ifname', description: 'Dummy device that routes the fake-ip IPv6 range.' }
		}
	}
};

export const TYPE_NAMES = keys(TYPES);

// value checks, they return an error message or null

function ip_with_prefix(value, family) {
	const parts = split(value, '/');
	if (length(parts) > 2) {
		return false;
	}
	const addr = iptoarr(parts[0]);
	const size = family == 4 ? 4 : 16;
	if (length(addr) != size || (family == 4 && index(parts[0], ':') >= 0)) {
		return false;
	}
	if (length(parts) == 2) {
		if (!match(parts[1], /^[0-9]+$/) || int(parts[1]) > size * 8) {
			return false;
		}
	}
	return true;
}

function port_range(value) {
	const m = match(value, /^([0-9]+)(-([0-9]+))?$/);
	if (!m) {
		return false;
	}
	const start = int(m[1]);
	const end = m[3] != null ? int(m[3]) : start;
	return start <= 65535 && end <= 65535 && start <= end;
}

function number_value(value) {
	return match(value, /^(0x[0-9a-fA-F]+|[0-9]+)$/) != null;
}

const FORMATS = {
	url: (v) => match(v, /^https?:\/\/[^[:space:]]+$/) ? null : 'must be an http:// or https:// URL',
	cron: (v) => match(v, /^[0-9A-Za-z*\/,-]+([ \t]+[0-9A-Za-z*\/,-]+){4}$/) ? null : 'must be a cron expression with 5 fields, e.g. "0 3 * * *"',
	ipaddrport: function(v) {
		const m = match(v, /^(\[([0-9a-fA-F:.]+)\]|([0-9.]*)):([0-9]+)$/);
		if (!m || int(m[4]) > 65535) {
			return 'must be "<ip>:<port>", with IPv6 in brackets, e.g. "[::]:9090" or "0.0.0.0:9090"';
		}
		if (m[2] != null && length(iptoarr(m[2])) != 16) {
			return 'has an invalid IPv6 address';
		}
		if (m[3] != null && m[3] != '' && length(iptoarr(m[3])) != 4) {
			return 'has an invalid IPv4 address';
		}
		return null;
	},
	cidr4: (v) => (index(v, '/') > 0 && ip_with_prefix(v, 4)) ? null : 'must be an IPv4 CIDR, e.g. "198.18.0.1/16"',
	cidr6: (v) => (index(v, '/') > 0 && ip_with_prefix(v, 6)) ? null : 'must be an IPv6 CIDR, e.g. "fdfe:dcba:9876::1/64"',
	ip4addr: (v) => ip_with_prefix(v, 4) ? null : 'must be an IPv4 address or CIDR',
	ip6addr: (v) => ip_with_prefix(v, 6) ? null : 'must be an IPv6 address or CIDR',
	macaddr: (v) => match(v, /^[0-9A-Fa-f]{2}(:[0-9A-Fa-f]{2}){5}$/) ? null : 'must be a MAC address like "aa:bb:cc:dd:ee:ff"',
	portrange: (v) => port_range(v) ? null : 'must be a port or port range, e.g. "443" or "8000-9000"',
	ports: (v) => length(filter(split(trim(v), /[ \t]+/), (x) => !port_range(x))) == 0 ? null : 'must be ports or port ranges separated by spaces, e.g. "80 443 8000-9000"',
	dscp: (v) => (match(v, /^[0-9]+$/) && int(v) <= 63) ? null : 'must be a DSCP value between 0 and 63',
	number: (v) => number_value(v) ? null : 'must be a decimal or 0x-prefixed hexadecimal number',
	fwmark: function(v) {
		const parts = split(v, '/');
		return (length(parts) <= 2 && length(filter(parts, (x) => !number_value(x))) == 0) ? null : 'must be "mark" or "mark/mask", e.g. "0x1" or "0x100/0xff00"';
	},
	network: (v) => match(v, /^[A-Za-z0-9_.-]+$/) ? null : 'must be an OpenWrt network name like "lan" or "wan"',
	ifname: (v) => match(v, /^[A-Za-z0-9_.-]{1,15}$/) ? null : 'must be a device name of at most 15 characters (letters, digits, "_", "-", ".")',
	identifier: (v) => match(v, /^[A-Za-z0-9_.-]+$/) ? null : 'may only contain letters, digits, "_", "-" and "."',
	cgroup: (v) => match(v, /^[A-Za-z0-9_.@-]+(\/[A-Za-z0-9_.@-]+)*$/) ? null : 'must be a cgroup path like "services/dnsmasq"',
	header_name: (v) => match(v, /^[!#$%&'*+.^_`|~0-9A-Za-z-]+$/) ? null : 'must be a valid HTTP header name',
	credential: (v) => index(v, ':') < 0 ? null : 'must not contain ":"',
	provider_name: (v) => index(v, ',') < 0 ? null : 'must not contain ","',
	safe_paths: (v) => length(filter(split(v, ':'), (x) => substr(x, 0, 1) != '/')) == 0 ? null : 'must be absolute paths separated by ":"',
	rule_provider_file: (v) => match(v, /^\/etc\/nikki\/run\/providers\/rule\/[^\/]+$/) ? null : 'must be a file in /etc/nikki/run/providers/rule, e.g. "/etc/nikki/run/providers/rule/direct.yaml"',
	rule_type: (v) => match(v, /^[A-Z][A-Z0-9-]*$/) ? null : 'must be a rule type such as DOMAIN-SUFFIX',
	profile: (v) => match(v, /^(file|subscription):.+$/) ? null : 'must be "file:<name>" or "subscription:<name>"',
	subscription: (v) => match(v, /^[A-Za-z0-9_]+$/) ? null : 'must be the name of a subscription'
};

export const SECTION_NAME_PATTERN = /^[A-Za-z0-9_]+$/;

const TRUE_WORDS = [ '1', 'true', 'yes', 'on', 'enable', 'enabled' ];
const FALSE_WORDS = [ '0', 'false', 'no', 'off', 'disable', 'disabled' ];

function scalar(value) {
	const t = type(value);
	if (t == 'string') {
		return value;
	}
	if (t == 'int' || (t == 'double' && value == int(value))) {
		return sprintf('%d', value);
	}
	if (t == 'double') {
		return sprintf('%s', value);
	}
	return null;
}

// NUL cannot be part of a regular expression, so look for it separately
export function has_control(value) {
	return match(value, /[\x01-\x1f\x7f]/) != null || index(value, '\0') >= 0;
};

function check_text(value) {
	if (has_control(value)) {
		return 'must not contain control characters such as line breaks';
	}
	if (value == HIDDEN) {
		return `is the placeholder "${HIDDEN}" of a hidden value, not a value: provide the new value, or leave the option out to keep the current one`;
	}
	return null;
}

function result(value, error) {
	return { value: value, error: error };
}

function coerce_text(format, value) {
	let text = scalar(value);
	if (text == null) {
		return result(null, 'must be a string');
	}
	if (format == 'rule_type') {
		text = uc(trim(text));
	} else if (format == 'macaddr') {
		text = lc(text);
	}
	let error = check_text(text);
	if (!error && format && FORMATS[format]) {
		error = FORMATS[format](text);
	}
	return result(error ? null : text, error);
}

function coerce_bool(value) {
	if (type(value) == 'bool') {
		return result(value ? '1' : '0', null);
	}
	const word = lc(scalar(value) ?? '');
	if (index(TRUE_WORDS, word) >= 0) {
		return result('1', null);
	}
	if (index(FALSE_WORDS, word) >= 0) {
		return result('0', null);
	}
	return result(null, 'must be a boolean');
}

function coerce_uint(value, max) {
	const text = scalar(value);
	if (text == null || !match(text, /^[0-9]+$/)) {
		return result(null, 'must be a non-negative integer');
	}
	if (max != null && int(text) > max) {
		return result(null, `must be between 0 and ${max}`);
	}
	return result(text, null);
}

function coerce_enum(values, value) {
	const choice = scalar(value);
	if (choice != null) {
		for (let v in values) {
			if (lc(v) == lc(choice)) {
				return result(v, null);
			}
		}
	}
	return result(null, `must be one of: ${join(', ', values)}`);
}

function coerce_list(format, value) {
	const items = type(value) == 'array' ? value : [ value ];
	const list = [];
	for (let i = 0; i < length(items); i++) {
		const item = coerce_text(format, items[i]);
		if (item.error) {
			return result(null, `item ${i} (${sprintf('%J', items[i])}) ${item.error}`);
		}
		if (item.value != '' && index(list, item.value) < 0) {
			push(list, item.value);
		}
	}
	return result(length(list) ? list : null, null);
}

// Convert a JSON value into an UCI value: a string, an array of strings, or null to unset.
// Returns { value, error }.
export function coerce(def, value) {
	if (value == null || value === '' || (type(value) == 'array' && length(value) == 0)) {
		return result(null, null);
	}
	if (def.type != 'list' && type(value) == 'array') {
		return result(null, 'must be a single value, not a list');
	}
	if (type(value) == 'object') {
		return result(null, 'must not be an object');
	}
	switch (def.type) {
	case 'bool':
		return coerce_bool(value);
	case 'uint':
		return coerce_uint(value, null);
	case 'port':
		return coerce_uint(value, 65535);
	case 'enum':
		return coerce_enum(def.values, value);
	case 'list':
		return coerce_list(def.item, value);
	default:
		return coerce_text(def.format, value);
	}
};

// Convert an UCI value into a JSON value for output.
export function present(def, value) {
	if (value == null) {
		return null;
	}
	if (def == null) {
		return value;
	}
	switch (def.type) {
	case 'bool':
		if (value === '1') {
			return true;
		}
		if (value === '0') {
			return false;
		}
		return value;
	case 'uint':
	case 'port':
		return (type(value) == 'string' && match(value, /^[0-9]{1,15}$/)) ? int(value) : value;
	case 'list':
		return type(value) == 'array' ? value : [ value ];
	default:
		return value;
	}
};

// Suggest option names close to a misspelled one.
export function suggest(name, candidates) {
	function distance(a, b) {
		const n = length(b);
		let prev = [];
		for (let j = 0; j <= n; j++) {
			prev[j] = j;
		}
		for (let i = 1; i <= length(a); i++) {
			const cur = [ i ];
			for (let j = 1; j <= n; j++) {
				const cost = substr(a, i - 1, 1) == substr(b, j - 1, 1) ? 0 : 1;
				cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + cost);
			}
			prev = cur;
		}
		return prev[n];
	}
	const lname = lc(name);
	const scored = [];
	for (let c in candidates) {
		const d = distance(lname, c);
		if (d <= 3 || index(c, lname) >= 0 || index(lname, c) >= 0) {
			push(scored, [ d, c ]);
		}
	}
	return map(slice(sort(scored, (x, y) => x[0] - y[0]), 0, 3), (x) => x[1]);
};

function describe_option(name, def) {
	let kind = def.type;
	if (def.type == 'enum') {
		kind = `one of ${join(' | ', def.values)}`;
	} else if (def.type == 'list') {
		kind = def.item ? `list of ${def.item}` : 'list of strings';
	} else if (def.format) {
		kind = `${def.type}, ${def.format}`;
	}
	const flags = [];
	if (def.required) {
		push(flags, 'required');
	}
	if (def.default != null) {
		push(flags, `default ${sprintf('%J', def.default)}`);
	}
	if (def.unique) {
		push(flags, 'unique');
	}
	if (def.readonly) {
		push(flags, 'read-only');
	}
	if (def.secret) {
		push(flags, 'secret');
	}
	let line = `- \`${name}\` (${kind}${length(flags) ? '; ' + join(', ', flags) : ''}): ${def.description}`;
	if (def.examples) {
		line += ` Examples: ${join(', ', map(def.examples, (x) => sprintf('%J', x)))}.`;
	}
	return line;
}

// Render the schema of the given section types as markdown.
export function describe(names) {
	const out = [];
	for (let name in names) {
		const t = TYPES[name];
		let how;
		if (t.named) {
			how = `Single section, address it as "${t.named}".`;
		} else if (t.named_items) {
			how = `List of named sections, address each by its name or as "@${name}[index]".`;
		} else {
			how = `List of anonymous sections, address them as "@${name}[index]" (0-based, -1 = last).`;
		}
		if (t.list && t.addable === false) {
			how += ' Entries cannot be added or deleted.';
		}
		if (t.readonly) {
			how += ' Read-only for MCP.';
		}
		if (t.gate) {
			how += ` Only used when ${t.gate} is true.`;
		}
		push(out, `## ${name}: ${t.title}`, `${t.description} ${how}`, '');
		for (let opt in t.options) {
			push(out, describe_option(opt, t.options[opt]));
		}
		push(out, '');
	}
	return join('\n', out);
};
