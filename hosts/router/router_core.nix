{
  config,
  lib,
  pkgs,
  inputs,
  ...
}:
{
  # 启用 IP 转发
  boot.kernel.sysctl = {
    "net.ipv4.conf.all.forwarding" = 1;
    "net.ipv4.conf.default.forwarding" = 1;
    # 开启 BBR
    "net.core.default_qdisc" = "fq";
    "net.ipv4.tcp_congestion_control" = "bbr";
  };

  networking.timeServers = [
    # 需要配置为 ip，否则断电重启后 mihomo 无法使用导致时间无法同步
    # mihomo也要配置 `- DST-PORT,123,DIRECT`
    "203.107.6.88" # 阿里云公共 NTP 核心
    "182.92.12.11" # 阿里云公共 NTP 备用
    "139.199.215.251" # 腾讯云公共 NTP
    "162.159.200.1" # Cloudflare全球授时
  ];
  services.timesyncd.settings.Time = {
    PollIntervalMinSec = 16;
    PollIntervalMaxSec = 32;
  };

  networking.useDHCP = false; # 全局禁用 useDHCP，因为我们将在 networkd 中手动配置
  networking.useNetworkd = true;
  services.resolved.enable = false;

  # 配置两个网口
  systemd.network = {
    enable = true;
    # WAN 口 (end0) - 从光猫获取 IP
    networks."10-wan" = {
      matchConfig.Name = "end0";
      networkConfig = {
        DHCP = "ipv4";
        IPv4Forwarding = "yes";
      };
      # 如果光猫改了桥接，则在此处配置拨号，当前按你要求直接连光猫
      dhcpV4Config.RouteMetric = 10;
    };
    # LAN 口 (enu1) - 静态 IP 10.1.1.1
    networks."20-lan" = {
      matchConfig.Name = "enu1";
      address = [ "10.1.1.1/24" ];
      networkConfig = {
        IPv4Forwarding = "yes";
        DHCPServer = "yes";
      };
      dhcpServerConfig = {
        PoolOffset = 10;
        PoolSize = 200;
        EmitDNS = "yes";
        DNS = [ "10.1.1.1" ]; # 让客户端使用路由器作为 DNS，这里不能写 127.0.0.1
      };
      dhcpServerStaticLeases = [
        # 这里不要对 Mac 等开启了 私有Wi-Fi地址 的设备配置静态ip，要不然会获取不到ip
        {
          MACAddress = "84:39:be:03:00:97";
          Address = "10.1.1.2";
        }
        {
          MACAddress = "B8:27:EB:C4:6D:E7";
          Address = "10.1.1.3";
        }
      ];
    };
  };

  # 配置NAT
  networking.nat = {
    enable = true;
    externalInterface = "end0"; # 替换为您的实际WAN口名称
    internalInterfaces = [ "enu1" ]; # 替换为您的实际LAN口名称
  };

  # 配置防火墙
  networking.firewall = {
    enable = true;
    allowedTCPPorts = lib.mkForce [ ];
    allowedUDPPorts = lib.mkForce [ ];
    interfaces."enu1" = {
      allowedTCPPorts = [
        22 # ssh
        53 # dns
        443
        7890
        45876 # beszel agent
      ];
      allowedUDPPorts = [
        53 # dns
        67 # DHCP Server, 不能关
        5353 # mDNS
      ];
    };
    # 信任 mihomo tun 模式的虚拟网卡
    trustedInterfaces = [ "Meta" ];
    # TUN 模式通常需要关闭反向路径过滤，否则包会被丢弃
    checkReversePath = false;
  };

  sops.secrets."mihomo.yaml" = {
    format = "binary";
    sopsFile = "${inputs.self}/secrets/router/mihomo.yaml.enc";
    mode = "0600";
    reloadUnits = [ "mihomo.service" ];
  };

  # 配置 Mihomo
  services.mihomo = {
    enable = true;
    tunMode = true;
    configFile = config.sops.secrets."mihomo.yaml".path;
    webui = pkgs.unstable.metacubexd;
  };

  systemd.services.mihomo = {
    serviceConfig = {
      # 允许绑定 53 这种特权端口
      AmbientCapabilities = [ "CAP_NET_BIND_SERVICE" ];
      CapabilityBoundingSet = [ "CAP_NET_BIND_SERVICE" ];
    };
  };

  # SmartDNS 服务配置
  services.smartdns = {
    enable = true;
    bindPort = 5300;
    settings = {
      prefetch-domain = true;
      speed-check-mode = "tcp:443,tcp:80,ping";
      log-level = "error";
      address = [
        "/.home/10.1.1.2"
        "/wifi.home/10.1.1.1"
        "/clash.home/10.1.1.1"
        "/adguard.home/10.1.1.1"
        "/ariang.home/10.1.1.3"
        "/bt.home/10.1.1.3"
        "/qbt.home/10.1.1.3"
      ];
      server-https = [
        "https://1.0.0.1/dns-query"
        "https://1.1.1.1/dns-query"
        "https://185.222.222.222/dns-query"
        "https://cloudflare-dns.com/dns-query -exclude-default-group"
      ];
      server-tls = [
        "8.8.8.8:853"
        "1.1.1.1:853"
      ];
      server = [
        "202.101.172.35 -group china -exclude-default-group"
        "202.101.172.47 -group china -exclude-default-group"
        "114.114.114.114 -group china -exclude-default-group"
        #"2a0c:b641:69c:7864:0:5:0:3"
      ];
    };
  };

  # AdGuard Home 将 DNS 请求转发给 SmartDNS (127.0.0.1:5300)
  services.adguardhome = {
    enable = true;
    openFirewall = false;

    settings = {
      dns = {
        bind_hosts = [
          "10.1.1.1"
          "127.0.0.1"
        ];
        port = 5301;
        # 配置上游为 SmartDNS
        upstream_dns = [
          "127.0.0.1:5300"
        ];
      };
    };
  };

  services.nginx.virtualHosts = {
    "_" = {
      default = true;
      globalRedirect = "home";
    };
    "wifi.home" = {
      locations."/" = {
        return = "302 http://tplogin.cn$request_uri";
      };
    };
    "clash.home" = {
      locations."/" = {
        proxyPass = "http://127.0.0.1:9090";
        proxyWebsockets = true;
      };
    };
    "adguard.home" = {
      locations."/".proxyPass = "http://127.0.0.1:3000";
    };
  };
}
