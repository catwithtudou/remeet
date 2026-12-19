# 数据契约与命令

应用数据为 UTF-8 JSON 数组，每项必须有字符串 `text`，可选 `source` 必须为字符串，`tags` 必须为字符串数组，均不可为 null。标签去首尾空白、去空项、按完整名称区分大小写去重并保留顺序。无标签时省略 `tags`，界面归“默认”。正文去首尾空白、跳过空白、按正文去重且第一条及其来源和标签优先，内部换行与 Unicode 保留。App 读取时忽略未知字段，脚本会报错以免丢失元数据。

```json
[
  {"text": "先验证问题，再优化方案。", "source": "flomo · 2026-09-29 10:00:00", "tags": ["思考"]},
  {"text": "多行内容\n仍属于同一条笔记。"}
]
```

`SKILL_DIR` 为当前 SKILL.md 所在目录，`WORK_DIR` 为独立任务目录，`INPUT_FILE` 为用户提供的文件。执行前核实路径，每轮用新输出名。

```sh
python3 "$SKILL_DIR/scripts/content.py" convert "$INPUT_FILE" \
  --format flomo-html --output "$WORK_DIR/candidates.json" --report "$WORK_DIR/conversion.json"

python3 "$SKILL_DIR/scripts/content.py" plan "$WORK_DIR/candidates.json" \
  --target "$HOME/Library/Application Support/NotchRecall/quotes.json" \
  --mode merge --output "$WORK_DIR/plan.json"
```

核对 `plan.json` 中的目标、模式和完整变更，按授权范围写入。

```sh
python3 "$SKILL_DIR/scripts/content.py" apply "$WORK_DIR/plan.json" \
  --app "$HOME/Applications/Remeet.app"
```

按实际安装位置填写 `--app`，省略时只处理文件。助手从 Info.plist 读取可执行文件名，仅当声明 `NotchRecallContentReloadVersion = 1`（0.2.4+）时发起重载，避免启动第二个实例。核实兼容后也可单独请求重载。

```sh
"/实际位置/Remeet.app/Contents/MacOS/Remeet" --reload-content \
  "$HOME/Library/Application Support/NotchRecall/quotes.json"
```

回执 `reloaded` 表示相同数据路径的运行实例已成功读取；`reload_failed`、`not_acknowledged`、`not_reloaded` 都不代表已生效。文件成功写入后即便重载失败也不自动回滚，下次启动或菜单重载仍可读取。启动失败/未运行不应循环尝试。

## patch 输入

```json
[
  {"old_text": "原来的整条正文", "text": "更新后的整条正文", "source": "手工整理"}
]
```

用 `plan --mode patch`。省略 `source` 或 `tags` 时保留对应原值。传入的 `tags` 会替换全部标签，`[]` 会清空标签。若旧正文出现外部变化，重新建立映射，不猜测对应关系。`remove` 输入为 `[{"text":"准确旧正文"}]`。

仅整理标签时，`text` 仍然必填并保持原文。假设原标签为 `["工作","待整理"]`，将“待整理”改成“阅读”，同时保留“工作”：

```json
[
  {"old_text": "原来的整条正文", "text": "原来的整条正文", "tags": ["工作", "阅读"]}
]
```

逐条生成目标数组，保留各自未指定的标签。标签需要 0.2.14+ App 和支持 tags 的助手，旧编辑器保存可能丢失未知字段。

## 备份与恢复

写入前按预览摘要检查目标，备份已有文件的原始字节，替换前再次核对。检查不提供跨进程写锁，避免并发导入。首次创建无旧文件备份，内容无变化时不写入、不备份。

恢复助手的 `import-backups/` 时，用选定备份作为 `plan --mode replace` 的输入，目标仍是正式 `quotes.json`。核对全池差异并取得授权后，对生成的计划执行 `apply`。App 的 `editor-backups/` 走[载入草稿](app-content.md)。

写入成功后，助手在 `import-backups/` 中保留本次备份，尽力清理到最近 10 份。清理失败可能多留。恢复时新增的备份也会触发轮换，所选最旧备份可能被删除。需长期保留时，先复制到独立目录。

`replace` 恢复要求当前目标仍是合法内容 JSON。损坏文件无法生成该预览；先保留损坏文件与有效备份，在独立路径核对修复候选，再按明确授权处理原文件，不删掉目标来绕过检查。
