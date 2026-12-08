#!/usr/bin/env bash

# Sourced by host commands after STATE_DIR and UI helpers are initialized.
VM_RUNTIME_DIR="${STATE_DIR}/microvm"
VM_PID_FILE="${STATE_DIR}/vm.pid"
VM_LOG_FILE="${STATE_DIR}/vm.log"
VM_JOB_LABEL="io.github.piktcai.tunlet.vm.$(printf '%s' "${STATE_DIR}" | shasum -a 256 | cut -c 1-16)"
TUNLET_RUNTIME="${TUNLET_RUNTIME:-microvm}"
if [[ -f "${STATE_DIR}/runtime-backend" ]] && \
   [[ "$(<"${STATE_DIR}/runtime-backend")" == microvm ]]; then
  TUNLET_RUNTIME=microvm
fi
if [[ -d "${VM_RUNTIME_DIR}" ]]; then
  TUNLET_RUNTIME=microvm
fi

tunlet_vm_running() {
  [[ -f "${VM_PID_FILE}" ]] || return 1
  local pid command
  IFS= read -r pid <"${VM_PID_FILE}"
  [[ "${pid}" =~ ^[0-9]+$ ]] || return 1
  kill -0 "${pid}" 2>/dev/null || return 1
  command="$(ps -p "${pid}" -o command= 2>/dev/null)" || return 1
  [[ "${command}" == "${STATE_DIR}/bin/tunlet-vm run --kernel ${VM_RUNTIME_DIR}/vmlinux "* ]]
}

tunlet_vm_start() {
  local secret_dir="$1"
  [[ -x "${STATE_DIR}/bin/tunlet-vm" && -s "${VM_RUNTIME_DIR}/vmlinux" && \
     -s "${VM_RUNTIME_DIR}/rootfs.sqsh" ]] || {
    tunlet_ui_error "MicroVM 运行文件不完整，请重新准备环境。" \
      "MicroVM runtime files are incomplete. Run setup again."
    return 1
  }
  : > "${VM_LOG_FILE}"
  chmod 600 "${VM_LOG_FILE}"
  launchctl submit -l "${VM_JOB_LABEL}" -o "${VM_LOG_FILE}" -e "${VM_LOG_FILE}" -- \
    "${STATE_DIR}/bin/tunlet-vm" run \
    --kernel "${VM_RUNTIME_DIR}/vmlinux" \
    --rootfs "${VM_RUNTIME_DIR}/rootfs.sqsh" \
    --pid-file "${VM_PID_FILE}" \
    --memory-mb 1024 --secret-dir "${secret_dir}" || {
      tunlet_ui_error "无法创建虚拟机任务，请先运行 stop 清理旧会话后重试。" \
        "Cannot create the VM task. Run stop to clear the previous session, then retry."
      return 1
    }
  local attempt
  for attempt in {1..30}; do
    if tunlet_vm_running; then
      chmod 600 "${VM_LOG_FILE}"
      return 0
    fi
    sleep 0.1
  done
  launchctl remove "${VM_JOB_LABEL}" 2>/dev/null || true
  tunlet_ui_error "MicroVM 未能启动，请查看运行日志。" "MicroVM failed to start. Inspect the runtime log."
  return 1
}

tunlet_vm_stop() {
  if tunlet_vm_running; then
    local pid attempt
    IFS= read -r pid <"${VM_PID_FILE}"
    kill -TERM "${pid}"
    for attempt in {1..10}; do
      tunlet_vm_running || break
      sleep 1
    done
    if tunlet_vm_running; then
      tunlet_ui_error "虚拟机未能停止，请查看运行日志。" "VM did not stop. Inspect the runtime log."
      return 1
    fi
  fi
  if command -v launchctl >/dev/null 2>&1; then
    launchctl remove "${VM_JOB_LABEL}" 2>/dev/null || true
  fi
  rm -f -- "${VM_PID_FILE}"
}

tunlet_runtime_logs() {
  if [[ "${TUNLET_RUNTIME:-container}" == microvm ]]; then
    tail -n "${1:-60}" "${VM_LOG_FILE}" 2>/dev/null || true
  else
    container logs -n "${1:-60}" tunlet 2>/dev/null || true
  fi
}
