import Foundation

public enum CloudInit {
    public static func render(script: String, instanceId: String = "heron-linux") -> (userData: String, metaData: String) {
        let encoded = Data(script.utf8).base64EncodedString()
        let firewall = Data(GuestEgressFirewall.script.utf8).base64EncodedString()
        let userData = """
        #cloud-config
        hostname: heron-linux
        manage_etc_hosts: true
        growpart:
          mode: auto
          devices: ['/']
        resize_rootfs: true
        users:
          - name: heron
            gecos: Heron
            groups: sudo
            shell: /bin/bash
            lock_passwd: false
            plain_text_passwd: heron
            sudo: ALL=(ALL) NOPASSWD:ALL
        ssh_pwauth: false
        disable_root: true
        package_update: false
        package_upgrade: false
        write_files:
          - path: /opt/heron/guest-agent.py
            permissions: "0755"
            encoding: b64
            content: \(encoded)
          - path: /etc/systemd/system/heron-guest-agent.service
            permissions: "0644"
            content: |
              [Unit]
              Description=Heron guest agent
              After=network.target
              [Service]
              ExecStart=/usr/bin/python3 /opt/heron/guest-agent.py
              Restart=always
              RestartSec=1
              [Install]
              WantedBy=multi-user.target
          - path: /opt/heron/install-gui.sh
            permissions: "0755"
            content: |
              #!/bin/sh
              apt-get update
              apt-get install -y xvfb xdotool scrot chromium-browser || apt-get install -y xvfb xdotool scrot chromium
          - path: /opt/heron/egress-firewall.sh
            permissions: "0755"
            encoding: b64
            content: \(firewall)
        runcmd:
          - modprobe vmw_vsock_virtio_transport || true
          - mkdir -p /mnt/heron/0 /mnt/heron/1 /mnt/heron/2 /mnt/heron/3
          - /opt/heron/egress-firewall.sh || true
          - systemctl enable --now heron-guest-agent.service
        """
        let metaData = "instance-id: \(instanceId)\nlocal-hostname: heron-linux\n"
        return (userData, metaData)
    }
}
