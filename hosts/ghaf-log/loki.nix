# SPDX-FileCopyrightText: 2022-2025 TII (SSRC) and the Ghaf contributors
# SPDX-License-Identifier: Apache-2.0
_:
let
  loki_data_dir = "/data/loki";
in
{
  systemd.tmpfiles.rules = [ "d ${loki_data_dir} 0750 loki loki - -" ];

  services.loki = {
    enable = true;
    dataDir = loki_data_dir;
    configuration = {
      auth_enabled = false;
      server = {
        http_listen_port = 3100;
        http_listen_address = "127.0.0.1";
        grpc_listen_address = "127.0.0.1";
        log_level = "warn";
      };

      common = {
        # Advertise loopback for internal gRPC callbacks, including the query frontend.
        instance_addr = "127.0.0.1";
        path_prefix = loki_data_dir;
        storage.filesystem = {
          chunks_directory = "${loki_data_dir}/chunks";
          rules_directory = "${loki_data_dir}/rules";
        };
        replication_factor = 1;
        ring.kvstore.store = "inmemory";
      };

      schema_config.configs = [
        {
          from = "2020-11-08";
          store = "tsdb";
          object_store = "filesystem";
          schema = "v13";
          index.prefix = "index_";
          index.period = "24h";
        }
      ];

      ruler = {
        alertmanager_url = "http://127.0.0.1:9093";
      };

      query_range.cache_results = true;

      limits_config = {
        max_global_streams_per_user = 40000; # default is 5000
      };
    };
  };
}
