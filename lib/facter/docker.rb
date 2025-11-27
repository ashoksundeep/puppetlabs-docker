# frozen_string_literal: true

require 'facter'
require 'json'

Facter.add(:docker_systemroot) do
  confine osfamily: :windows
  setcode { Puppet::Util.get_env('SystemRoot') }
end

Facter.add(:docker_program_files_path) do
  confine osfamily: :windows
  setcode { Puppet::Util.get_env('ProgramFiles') }
end

Facter.add(:docker_program_data_path) do
  confine osfamily: :windows
  setcode { Puppet::Util.get_env('ProgramData') }
end

Facter.add(:docker_user_temp_path) do
  confine osfamily: :windows
  setcode { Puppet::Util.get_env('TEMP') }
end

docker_command = if Facter.value(:kernel) == 'windows'
                   'powershell -NoProfile -NonInteractive -NoLogo -ExecutionPolicy Bypass -c docker'
                 else
                   'docker'
                 end

def interfaces
  val = Facter.value(:interfaces)
  return [] if val.nil? || val == ''

  val.split(',')
end

def run_command_safe(cmd, timeout_seconds = 90)
  Facter::Core::Execution.execute(
    cmd,
    timeout: timeout_seconds,
    on_fail: '',
  )
rescue StandardError => e
  Facter.debug("run_command_safe failed for '#{cmd}': #{e.class}: #{e.message}")
  ''
end

Facter.add(:docker_version) do
  confine { Facter::Core::Execution.which('docker') }
  setcode do
    raw = run_command_safe("#{docker_command} version --format '{{json .}}'")
    if raw.nil? || raw.strip == ''
      nil
    else
      begin
        JSON.parse(raw)
      rescue JSON::ParserError => e
        Facter.debug("docker_version: JSON parse failed: #{e.class}: #{e.message}")
        nil
      end
    end
  end
end

Facter.add(:docker_client_version) do
  setcode do
    dv = Facter.value(:docker_version)
    # prefer Client.Version, fallback to Version (use safe navigation)
    client = dv&.fetch('Client', nil)
    if client&.is_a?(Hash) && client&.[]('Version')
      client['Version']
    else
      dv&.[]('Version')
    end
  end
end

Facter.add(:docker_server_version) do
  setcode do
    dv = Facter.value(:docker_version)
    server = dv&.fetch('Server', nil)
    if server&.is_a?(Hash)
      server['Version']
    else
      nil
    end
  end
end

Facter.add(:docker_worker_join_token) do
  confine { Facter::Core::Execution.which('docker') }
  setcode do
    info_raw = run_command_safe("#{docker_command} info --format '{{json .}}'")
    if info_raw.nil? || info_raw.strip == ''
      nil
    else
      begin
        info = JSON.parse(info_raw)
        swarm = info.fetch('Swarm', {})
        if swarm&.is_a?(Hash) && swarm&.[]('LocalNodeState') == 'active'
          token_raw = run_command_safe("#{docker_command} swarm join-token worker -q")
          token = token_raw&.strip
          (token == '') ? nil : token
        else
          nil
        end
      rescue JSON::ParserError => e
        Facter.debug("docker_worker_join_token: JSON parse failed: #{e.class}: #{e.message}")
        nil
      end
    end
  end
end

Facter.add(:docker_manager_join_token) do
  confine { Facter::Core::Execution.which('docker') }
  setcode do
    info_raw = run_command_safe("#{docker_command} info --format '{{json .}}'")
    if info_raw.nil? || info_raw.strip == ''
      nil
    else
      begin
        info = JSON.parse(info_raw)
        swarm = info.fetch('Swarm', {})
        if swarm&.is_a?(Hash) && swarm&.[]('LocalNodeState') == 'active'
          token_raw = run_command_safe("#{docker_command} swarm join-token manager -q")
          token = token_raw&.strip
          (token == '') ? nil : token
        else
          nil
        end
      rescue JSON::ParserError => e
        Facter.debug("docker_manager_join_token: JSON parse failed: #{e.class}: #{e.message}")
        nil
      end
    end
  end
end

Facter.add(:docker) do
  confine { Facter::Core::Execution.which('docker') }
  setcode do
    client_version = Facter.value(:docker_client_version)
    if client_version&.match?(%r{\A(1\.1[3-9]|[2-9]|\d{2,})\.})
      info_raw = run_command_safe("#{docker_command} info --format '{{json .}}'")
      return nil if info_raw.nil? || info_raw.strip == ''

      begin
        docker = JSON.parse(info_raw)
      rescue JSON::ParserError => e
        Facter.debug("docker fact: info JSON parse failed: #{e.class}: #{e.message}")
        return nil
      end

      docker['network'] = {}
      docker['network']['managed_interfaces'] = {}

      network_list = run_command_safe("#{docker_command} network ls | tail -n +2")
      if network_list.nil? || network_list.strip == ''
        return docker
      end

      names = []
      ids = []
      network_list.each_line do |line|
        parts = line.split
        next if parts.empty?

        ids << parts[0]
        names << parts[1]
      end

      names.each do |network|
        inspect_raw = run_command_safe("#{docker_command} network inspect #{network}")
        next if inspect_raw.nil? || inspect_raw.strip == ''

        begin
          data = JSON.parse(inspect_raw)
        rescue JSON::ParserError
          next
        end

        next unless data.is_a?(Array) && !data.empty?

        docker['network'][network] = data[0]

        # explicit safe extraction of ID (Id or id)
        obj = docker['network'][network]
        id_val = obj&.[]('Id') || obj&.[]('id')
        next unless id_val&.length.to_i >= 12

        network_id = id_val[0..11]

        next unless interfaces&.is_a?(Array)

        interfaces.each do |iface|
          if iface&.include?(network_id)
            docker['network']['managed_interfaces'][iface] = network
          end
        end
      end

      docker
    else
      nil
    end
  end
end
