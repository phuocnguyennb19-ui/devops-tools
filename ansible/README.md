# ansible

Deploy qua SSH lên server Debian/Ubuntu:

| Playbook | Việc làm |
|---|---|
| `playbooks/bootstrap.yml` | Cài Docker + Compose, rsync/make/openssl, swap 8 GB, `vm.max_map_count`, network `devops-net` |
| `playbooks/tools.yml` | Copy các stack trong thư mục gốc của repo vào `/opt/devops-stacks`, chạy `scripts/init.sh`, build, `compose up`, chờ healthy |
| `playbooks/apps.yml` | Checkout repo app, build image trên server, migrate, `compose up`, tự rollback nếu không healthy |
| `playbooks/site.yml` | Cả ba, theo thứ tự trên |

## Chuẩn bị

```bash
pipx install ansible-core
ansible-galaxy collection install -r requirements.yml
```

- `inventories/<env>/hosts.yml`: thay địa chỉ mẫu `192.0.2.x` và `ansible_user`.
- User SSH cần **sudo không mật khẩu**: rsync không nhập được mật khẩu sudo.
- Host key phải có sẵn trong `known_hosts` (SSH vào một lần và đối chiếu fingerprint).
- `inventories/<env>/group_vars/all/main.yml`: chọn `stack_enabled`, `stack_env`, `app_list`.
- Secret không tự sinh được: copy `vault.yml.example` thành `inventories/<env>/group_vars/all/vault.yml`, điền,
  rồi `ansible-vault encrypt`. Khi chạy thêm `--ask-vault-pass`.

## Chạy

```bash
ansible-playbook -i inventories/dev playbooks/bootstrap.yml
ansible-playbook -i inventories/dev playbooks/tools.yml                       # mọi stack trong stack_enabled
ansible-playbook -i inventories/dev playbooks/tools.yml -e only=valkey,kafka   # chỉ vài stack
ansible-playbook -i inventories/dev playbooks/apps.yml -e only=users-api
```

Xem trước bằng `--check --diff` (không chạy init, build hay compose). Staging và prod bị chặn nếu thiếu
`-e confirm_env=stg` hoặc `-e confirm_env=prod`.

## Thử trên máy cá nhân

`local/server.sh` dựng một container Debian có SSH và Docker riêng bên trong, đóng vai một server mới:

```bash
local/server.sh up
ansible-playbook -i inventories/local playbooks/bootstrap.yml
ansible-playbook -i inventories/local playbooks/tools.yml -e only=postgres,valkey
local/server.sh ssh                                  # vào server; sudo docker ps
local/server.sh ssh -N -L 3002:127.0.0.1:3002        # mở metabase ở http://localhost:3002
local/server.sh rm                                   # xoá server cùng mọi dữ liệu trong đó
```

## Tool (stack)

- Thứ tự và phụ thuộc nằm ở `stack_catalog` trong `roles/stack/defaults/main.yml`. Các stack dùng PostgreSQL chung
  phải ở cùng host với `postgres`.
- `valkey` lấy từ `redis` (Valkey 9).
- `.env` và `secrets/` được tạo trên server, không bao giờ bị ghi đè hay copy từ máy bạn. Hãy backup
  `/opt/devops-stacks/*/secrets`: mất khoá của metabase/peerdb là không giải mã được dữ liệu cũ.
- **Cỡ máy:** RAM của từng tool theo profile `min` (máy 16 GB) hoặc `max` (máy 32 GB), tự chọn theo RAM của host.
  Nâng EC2 xong chỉ cần chạy lại `tools.yml`; các tool đổi giới hạn sẽ restart. Ép bằng `-e stack_size=min`.
- **Nâng cấp:** đổi tag trong `stack_env`, ví dụ `postgres: {POSTGRES_STACK_TAG: 2026.12.24-1}`. Sửa `.env.example`
  không đủ, vì `init.sh` giữ giá trị cũ. Nếu giữ nguyên tag thì cần `-e rebuild=true`.
- **Rollback:** đặt lại tag cũ rồi chạy lại. Nâng cấp Kong cần `make migrate` trước (xem `kong/README.md`).
- Kong luôn báo `changed`: container `kong-migrations` chạy lại mỗi lần, `kong` thì không khởi động lại.
- `monitor` cần `TELEGRAM_CHAT_ID`, `GRAFANA_ROOT_URL` trong `stack_env` và token Telegram trong vault.
- Playbook không chạy các bước quét của `deploy.sh`/`make` (trivy, hadolint): chạy chúng trước khi đổi tag.
- Xoá tên khỏi `stack_enabled` không dừng stack đang chạy, và file đã xoá trong repo vẫn còn trên server
  (đáng chú ý với `openresty/config/nginx/conf.d`).

## Application

Repo app theo đúng quy ước của `devops-ci-template`: `compose.yml` có `name`, dùng `${APP_IMAGE}`, `${APP_ENV_FILE}`,
có healthcheck, và service `migrate` nếu bật `migrate: true`.

- Checkout trên máy chạy Ansible bằng quyền Git của bạn; server không giữ credential Git.
- Image là `<name>:<8 ký tự SHA>`. Bản healthy gần nhất có thêm tag `<env>-stable`, là đích rollback tự động.
  Rollback không hoàn tác migration.
- `migrate` chạy ở mỗi lần deploy, nên lệnh migrate phải chạy lại được.
- **Rollback thủ công:** đặt `version` về tag cũ rồi chạy lại.
- Thư mục `src` trên server được đồng bộ có xoá: dữ liệu phải nằm trong named volume, hoặc khai báo ở `keep`.
- Env file của staging/prod: mã hoá bằng `ansible-vault encrypt`, playbook tự giải mã khi copy.
