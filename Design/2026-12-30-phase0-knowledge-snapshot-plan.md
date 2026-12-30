# Phase 0 与 knowledge_snapshot 实施方案

> **当前状态：仅完成文档审查与修订，未实施。** 下列“新建”“运行”“提交”和复选框均为未来实现步骤；本轮不得创建源码、测试、配置、仓库或容器。代码仓根目录 `D:\Workspace\Project 1\src` 必须保持当前空目录状态。
>
> **给未来执行 Agent：** 用户授权实现后，逐任务使用 executing-plans 技能推进，先读本方案和只读设计规格。本文不授权启动实现，也不要求派生工作 Agent。所有未勾选验收项均须实测，文档审查通过不等于运行安全已经得到验证。

**目标（Goal）：** 建立 D 盘本地环境，试采 GitHub 数据，冻结可证明截止前可用的知识与原始题面，隔离标准答案，验证不可变快照、三路检索与成本预算。

**架构（Architecture）：** `D:\Workspace\Project 1\src` 是整个代码仓根目录，与 `Design` 平级；Python 包直接位于仓根的 `supportgraph/`，采用 flat layout。同步写最新源表及追加历史版本；构建器只从可证明的源版本生成独立正文、向量和词法索引。在线和评测都读取固定的不可变 `knowledge_context_id`，不直接检索最新源表。

**技术栈（Tech Stack）：** Python >=3.11、uv + Hatchling、Pydantic v2、SQLAlchemy 2 async + psycopg3、Alembic、PostgreSQL 16（vector、pg_trgm）、Redis 7、httpx、pytest/pytest-asyncio、respx、ruff。

**只读规格（Spec）：** `D:\Workspace\Project 1\Design\2026-12-29-supportgraph-design.md`；依据第三部分 0、1、2、3.2、6、7 和第四部分 Phase 0 与补充验收。代码仓路径以用户最新确认及本方案为准，不回写设计稿。统计视图、Text-to-SQL、审批、运行器和 HTTP/MCP 留到对应 Phase；不提前授予未来功能权限。

---

## 全局硬约束与工作目录

1. 唯一代码仓根为 `D:\Workspace\Project 1\src`；`pyproject.toml`、`uv.lock`、`docker-compose.yml`、`alembic.ini`、`alembic/`、`scripts/`、`tests/`、`config/` 与 `supportgraph/` 均直接放在该根下。禁止再次创建内层源码根，导入只能使用 `supportgraph.*`。
2. 持久数据、清单、标注、报告、缓存和受管 Python 都在 `D:\Workspace\Project 1`。Docker Desktop 的镜像/WSL2 虚拟磁盘也必须有实际 D 盘位置证据；未知或仍在 C 盘为环境验收失败，不只告警放行。不保证 Windows 自身日志或既有软件安装完全不写系统盘。
3. Docker 仅发布 `127.0.0.1:5432:5432` 与 `127.0.0.1:6379:6379`；使用项目专用网络。Postgres 不使用 trust 认证；所有运行角色均不是 superuser、对象 owner 或 owner 成员。
4. 秘钥只通过进程环境注入，不写真实 `.env`、配置、命令参数、SQL 日志、异常、报告或 Git。环境模板只给变量名和空占位，未设置时失败，不能将占位字符串当密码。禁止打印 Settings、DSN、HTTP Authorization、完整响应体、`docker inspect` 的全部环境和 `docker compose config --environment`。
5. 全部时间为带时区 UTC/timestamptz；朴素时间、缺失或歧义时间不能参与历史准入。内容/清单哈希为 64 位小写十六进制 SHA-256，Git commit/blob 使用 Git 原生对象 ID，二者不能混用。
6. `category` 仅 `bug/usage_question/feature_request/other`；规则优先级 `bug > feature_request > usage_question > other`。冲突记 `label_conflict=true`；模块未命中为 `general`；priority 为 `P0–P3`。规则标签不能代替人工 GT。
7. 重复状态仅 `none/candidate/confirmed/unmarked/cross_repo/pr_target/unresolved`；`is_duplicate=false` 时三个 `duplicate_of_*` 字段全 NULL。缺资料不当作已确认非重复；确认重复与可计分资格分开。
8. 知识可用时间严格 `< eval_cutoff_at`，测试问题 `created_at >= eval_cutoff_at`；相等记录不入 KB。冻结正文确定后生成向量/索引，不从 live 摘要、标签、解决回复或旧向量反推。
9. `knowledge_revisions` 的 eval/live 父记录、eval 元数据及其 KB/题面/GT 子记录冻结后都禁止 INSERT 追加、UPDATE、DELETE、TRUNCATE 和移动归属；来源审计也不得覆写。所有数据库写事务按同一父行加锁顺序操作。
10. 默认每路召回 20；RRF k=60、等权、rank 从 1 开始，缺席计 0，并列按稳定 ID 升序。KB 按 evidence_id 去重 Top-6；查重先排除文档、自身及非 Issue，再按 Issue Node ID 聚合 Top-5。
11. `eval:` 只接受已冻结、完整性校验成功、角色获准的指定快照；错误、空结果、模型不匹配时也不回退 live 或外网。Embedding 缓存键为 `emb:{provider}:{model_revision}:{dim}:{normalizer_version}:{sha256(normalized_text)}`；检索缓存另含 context_id 和检索配置版本。
12. 任何真实付费 Embedding 请求（含重试）都先在 Postgres 原子预留每日预算；Redis 不承担唯一预算/同步/快照事实。未知价格严格预算下拒绝调用；离线测试使用假模型，不能偷跑真实 API。

### PowerShell 与路径统一约定

全文未来命令以 Windows PowerShell 5.1 兼容语法书写。先执行以下环境准备，再运行任何 uv、pip、Docker、Alembic 命令；`.env.example` 本身不会设置当前 shell 的缓存路径。带空格绝对路径用单引号；YAML 路径用单引号和正斜杠；TOML 使用正斜杠或字面量字符串。不要在 YAML 双引号中直接写未转义的 Windows 反斜杠。

```powershell
Set-Location -LiteralPath 'D:\Workspace\Project 1\src'
$env:UV_CACHE_DIR = 'D:\Workspace\Project 1\.cache\uv'
$env:PIP_CACHE_DIR = 'D:\Workspace\Project 1\.cache\pip'
$env:UV_PYTHON_INSTALL_DIR = 'D:\Workspace\Project 1\.cache\python'
$env:UV_PYTHON_BIN_DIR = 'D:\Workspace\Project 1\.cache\python-bin'
$env:UV_PROJECT_ENVIRONMENT = 'D:\Workspace\Project 1\src\.venv'
$env:TEMP = 'D:\Workspace\Project 1\.cache\tmp'
$env:TMP = $env:TEMP
$env:PYTHONPYCACHEPREFIX = 'D:\Workspace\Project 1\.cache\pycache'
New-Item -ItemType Directory -Force -Path $env:UV_CACHE_DIR, $env:PIP_CACHE_DIR, $env:UV_PYTHON_INSTALL_DIR, $env:UV_PYTHON_BIN_DIR, $env:TEMP, $env:PYTHONPYCACHEPREFIX | Out-Null
```

这段是未来实现命令，本轮不执行。真实凭据由本机安全注入器设置环境，避免在 PowerShell 历史中敲入秘钥字面量；变量采用 `GITHUB_TOKEN`、`EMBEDDING_API_KEY`、`SUPPORTGRAPH_*_PASSWORD`、`SUPPORTGRAPH_LOCAL_TOKEN`（未来 HTTP 头 `X-SupportGraph-Local-Token` 的来源）。脚本运行模式仅校验自身所需变量，离线测试不要求 GitHub/Embedding 秘钥。

所有后续命令独立执行；任何原生命令非零退出就停止后续步骤（脚本逐条检查 `$LASTEXITCODE`；仅设 `$ErrorActionPreference='Stop'` 不能捕获所有原生命令失败）。命令列表不使用分号冒充失败短路。Git 若仓根尚未初始化才 `git -C 'D:\Workspace\Project 1\src' init`；提交前核查 staged 文件，只提交本任务明确文件和 `uv.lock`，不执行无范围的 `git add .`。

---

## 目录与文件责任（仅规划）

```text
D:\Workspace\Project 1\
├── Design/                                      # 本方案与只读规格，不属于代码仓
├── data/                                        # 仓外：数据库、标注、原始存档、清单
├── .cache/                                      # 仓外：uv/pip/Python/临时与字节码缓存
└── src/                                         # 唯一代码仓根
    ├── pyproject.toml
    ├── uv.lock
    ├── .env.example                              # 仅空占位及非秘密配置说明
    ├── .gitignore
    ├── docker-compose.yml
    ├── alembic.ini
    ├── alembic/
    │   ├── env.py                                # 从文件位置解析仓根；异步 owner 迁移
    │   ├── script.py.mako                        # 迁移模板，无秘钥
    │   └── versions/0001_phase0_knowledge_schema.py
    ├── scripts/
    │   ├── verify_d_drive_env.ps1
    │   ├── bootstrap_database.py                 # 管理连接创建角色/库/扩展、运行角色密码
    │   └── sync_and_freeze.py                    # 分步 CLI，不绕过人工标注
    ├── config/repos/fastapi.yaml
    ├── supportgraph/
    │   ├── __init__.py
    │   ├── config.py
    │   ├── db/{__init__.py,engine.py,tables.py}
    │   └── knowledge_snapshot/
    │       ├── __init__.py
    │       ├── models.py
    │       ├── rules.py
    │       ├── duplicates.py
    │       ├── chunker.py
    │       ├── embeddings.py
    │       ├── budget.py
    │       ├── github_sync.py
    │       ├── snapshot.py
    │       └── retriever.py
    ├── tests/
    │   ├── conftest.py
    │   └── knowledge_snapshot/
    │       ├── test_schema_immutability.py
    │       ├── test_rules_and_chunker.py
    │       ├── test_duplicates.py
    │       ├── test_embeddings_cache.py
    │       ├── test_budget.py
    │       ├── test_github_sync.py
    │       ├── test_snapshot_isolation.py
    │       └── test_hybrid_retriever.py
    └── evals/reports/                            # 未来生成的脱敏试采报告，默认忽略
```

相对文件路径均相对代码仓根；数据路径必须解析到实际 D 盘并校验边界，不跟随指向其他盘的 junction/symlink。配置和 CLI 默认值从脚本/包的文件位置解析仓根，不能依赖调用者碰巧位于 scripts 目录。仓外 data 不会被仓内 `.gitignore` 保护，需明确 ACL 和备份规则，禁止运行把整个 Project 1 上传的命令。

---

## 数据、权限与冻结共同合同

### A. Phase 0 表、约束与迁移

保持设计稿的 11 张知识域表，另加落实付费预算所需的 2 张基础账本表，共 13 张业务表（不含 Alembic 自有版本表）。不为“11 张”省略预算硬上限；分析与分诊表不在本次迁移中创建。

| 表 | 本阶段必须具备的键、字段和约束 |
| :--- | :--- |
| issues | UUID id；UNIQUE(repo,source_type,source_node_id)，source_type 为 issue/discussion；设计稿第三部分 2 的最新标题/正文、状态、规则、回复、重复、时间与向量字段逐项建模。Discussion 的 state/closed_at 可 NULL，is_answered/source_state 独立保存；未回复的首次回复 ID/时间/秒数全 NULL，不填 0。允许尚未分类为 NULL。记录 tombstone、不可访问原因和观测时间。 |
| issue_comments | UUID id、FK issue_id RESTRICT、UNIQUE(comment_node_id)，作者可 NULL（删号），body 可 NULL（不可访问）但不能伪造为空的可证明正文；记录 association/is_bot、创建/编辑/观察时间和内容哈希。回答/嵌套回复保留对象类型与父 ID。 |
| source_versions | UUID id；源对象类型、repo/Node ID、标题/正文的实际不可变 payload、源创建/编辑/观察时间、content_sha256、版本证明和存档引用/存档哈希。UNIQUE(repo,object_type,source_node_id,version_fingerprint)，指纹是源版本时间/内容/证明制品哈希的规范非 NULL 哈希，不含每次变化的本地 observed_at，避免 NULL 时间绕过幂等唯一键；同时间不同正文不得覆盖。组合工单证据保存组成版本 ID/哈希列表；关闭/重开、Discussion 回答采纳等历史状态证明也保存版本 payload。全表 append-only，不能只保存一个会漂移的 URL。 |
| duplicate_events | 本地 UUID PK，UNIQUE(repo,issue_node_id,event_id,event_payload_sha256)，保留 GitHub event_id、类型、created_at、canonical 全身份、duplicate.id 和首次观察信息；同事件后来因可见性变化出现不同 payload 追加观察版本，不覆盖旧 canonical=null。每次完整 Timeline 扫描将有序 event_id/payload哈希/跨页 ordinal、scan_id 与顺序指纹存为不可变 source_versions(object_type=timeline_scan)，sync_state 只记录工作游标和该扫描版本引用。回放必须选定一个完整扫描版本，不能从多次扫描拼出排序。 |
| doc_chunks | 按(repo,commit,blob,path,lang,chunker_version,normalizer_version,chunk_index,chunk_hash,embedding_revision,embedding_dim)唯一；原文、标题路径、向量模型精确版本/维度、tsv_en 与可复查文档证明。不同模型向量另存新行，不能与旧模型唯一键冲突。仅文本同步时可暂存于 source_versions，选定模型后再生成 doc_chunks，不用可 NULL 的模型字段破坏幂等键。 |
| sync_state | PK(repo,source_type,sync_kind)；sync_kind 区分 issues、discussions、docs 及每个父对象的 comments/replies/timeline。保存 scan_id、查询指纹、稳定扫描起点/观察起止、next_cursor、已提交页、已完成高水位与本次临时高水位、partial/complete、截断/错误原因、覆盖轴/过滤、规则版本和已发布 context。每个父对象的游标不可串用。 |
| knowledge_revisions | text context_id PK，命名空间 eval:/live: 与 kind 一致，status 仅 building/frozen；repo、build_token、配置版本/完整配置、内容 manifest 原始规范字节及 SHA-256、发布时间。KB 的父表；eval 与 live 一样不可变。 |
| eval_snapshots | snapshot_id PK/FK knowledge_revisions；设计稿全部元数据、cutoff/doc 证明、配置/模型/标注版本、计数/排除摘要/seed；完整 manifest 原始规范字节与 manifest_sha256；另存不含 GT/排除明细的 infer_manifest 原始字节及摘要（KB/题面 ID、内容哈希和配置），以及唯一 infer_login_role，用于数据库限定该快照的推理登录角色。eval 两父状态在提交时必须一致。 |
| kb_snapshot_items | PK(snapshot_id,evidence_id)，snapshot_id FK knowledge_revisions(context_id)；item_type 仅 doc/issue；source_type 为 doc/issue/discussion，item_type=doc 对应 doc，其余为 issue；repo、lang、location_label、源版本和组成版本引用、chunk_index、frozen_content/content_sha256、embedding/revision/dim、tsv_en。Discussion 可用于 KB 但不得进入 Issue 查重。 |
| eval_inputs | PK(snapshot_id,issue_id)、UNIQUE(snapshot_id,source_node_id)、split 仅 eval_dev/eval_holdout；标题/正文/创建时间/作者、input_sha256、原始题面证明。只存题面与必要身份字段，不存标签、答案、解决状态或后续评论。FK eval_snapshots，源关联删除 RESTRICT。 |
| eval_ground_truth | PK/FK(snapshot_id,issue_id)引用同版本 input；设计稿 gold_*、canonical_in_kb、relation_as_of、annotation_sources、answerability、reviewer/reviewed_at、annotation_version/adjudication_note 全部保留。split 与 input 必须相等。引用的 evidence 必须属于同一 snapshot；answerable 必须有非空有效引用。冻结前逐题一一配对，未审题移入排除清单。 |
| budget_accounts | PK(UTC budget_day,currency)，limit/reserved/settled 数值及 CHECK 非负；每日默认 MAX_DAILY_BUDGET_CNY=15.0 是初始配置，实际试采可收紧。 |
| budget_calls | UUID call_id PK、account FK、request fingerprint、provider/model/price_version、预留/实结、状态/尝试/幂等键、unknown 标记；持久化每次实际付费尝试。超时未知费用仍占预留，不用“请求失败”自动释放。 |

共同 CHECK：合法枚举、哈希正则、非负时间差、正维度/编号、布尔与 NULL 联动（确认重复必须有完整目标身份）；外键列建查询索引，审计链不使用破坏性 CASCADE。全量字段依设计第三部分 2 对照，不以本表摘要删掉设计字段。GT 引用数组由构建校验器及冻结前校验检查，不能声称 PostgreSQL 普通数组 FK 已保证。

小样本 pgvector 先采用按 context/revision/dim 过滤后的精确余弦排序，避免近似索引过滤后少召回；不强行混建异维度 ANN 索引。CHECK `vector_dims(embedding)=embedding_dim`、模型配置维度匹配，拒绝 NaN/Inf/零范数/错误 batch 数量；索引采用 `(snapshot_id,source_type,source_node_id)` B-tree、`tsv_en` GIN、`frozen_content gin_trgm_ops` GIN。将来启用 ANN 必须按模型版本/维度隔离并验证 Recall。

### B. 角色引导与最小权限

bootstrap 管理连接和对象迁移分开，不能让 NOLOGIN owner 直接登录。未来先用 Docker 的管理账户在本项目独占数据库中建立 NOLOGIN `supportgraph_owner`、LOGIN `supportgraph_migrator` 和独立运行角色；仅 migrator 被授予显式 SET ROLE owner 的能力，默认不继承。bootstrap 负责角色、数据库、扩展和密码更新；Alembic 在 migrator 会话 `SET ROLE supportgraph_owner` 后创建对象。密码不进入版本迁移文件，角色是集群对象，不在 downgrade 中擅自 DROP ROLE。

| 身份 | 唯一获准能力 |
| :--- | :--- |
| bootstrap admin | 创建独占库、角色、vector/pg_trgm、显式口令；只用于初始化/测试建库，不注入应用、同步或推理进程。 |
| migrator → owner | DDL/Alembic；独立连接，owner 为 NOLOGIN。其他任何运行角色都不能 SET ROLE 到这两个角色。 |
| supportgraph_sync | 读写 issues/comments/sync_state、追加 source_versions/duplicate_events/doc_chunks；不授 UPDATE/DELETE 历史表、不授任何冻结域写权限或 GT 读取。Embedding 预算通过受限账本接口处理。 |
| supportgraph_builder | 只读源历史、在 building 阶段写父/子快照、导入标注并冻结；可信离线工具专用，无 CREATE/ALTER/TRUNCATE/禁用触发器能力；不得用于模型推理。 |
| supportgraph_app | 只读已发布 live 内容/安全元数据视图；无 GT、源表、冻结写或 builder 权限。Phase 1 再按实际需求增量授权。 |
| supportgraph_eval_infer（及后续每快照独立登录身份） | 仅 SELECT 安全视图 v_eval_context、v_eval_kb_items、v_eval_inputs；无底表权限、GT/annotation_sources/source_versions/duplicate_events/完整 manifest 权限，无角色成员关系。 |
| supportgraph_eval_scorer | 读取指定评测输入/KB/GT 和受限完整清单用于独立核验评分；无快照修改与原始检索结果修改能力。Phase 0 只实现检索消融的独立指标步骤，不实现分诊/SQL 评分运行器。 |

推理视图由 NOLOGIN owner 持有、默认 owner 权限、显式列且 security_barrier；每行要求 eval 父表 frozen 且 `infer_login_role = session_user::text`。角色与单个快照一一绑定，冻结时固化；第二个快照使用新登录身份，不能改旧父行或复用身份。视图不能用可由客户端 SET 的自定义 GUC 作为唯一授权。测试必须直接以推理凭据连接：猜测另一 snapshot_id/live ID、SET ROLE、读 source/GT、越界 join 都失败或零行；可信 SQL 仍始终带 `WHERE snapshot_id=:context_id`。推理引擎的 credentials 和 context_id 不匹配立即拒绝。

视图投影固定：v_eval_context 仅 context_id、repo、status、cutoff、检索/模型配置及安全 infer_manifest 字节/摘要；v_eval_kb_items 仅本次 KB 的检索/证据所需字段；v_eval_inputs 仅冻结题面、split、input_sha256 和原始题面版本证明的安全引用。原始题面证明若含人工裁决附件或私有来源，只给哈希/引用标识，不投影附件全文。live 对应 v_live_context/v_live_kb_items 仅返回 frozen live，不含 eval/GT。所有 items 视图保留 snapshot_id 列用于受信参数绑定。bootstrap 增加受控 --infer-role 参数以创建后续快照的独立登录角色并授予这三个 eval 视图；名称/目标库校验与密码环境注入沿用引导规则，builder 不自行 CREATE ROLE。

回收 PUBLIC 对数据库 CREATE/TEMP、public schema CREATE/USAGE 及业务表/序列/自定义函数权限；仅逐对象授予所需权限。实际对象 creator 为 owner，配置其默认权限（函数 PUBLIC EXECUTE 在全局回收）；扩展安装于可定位 schema，其必要类型/操作符函数按角色逐签名授权并做真实检索冒烟。运行角色统一 NOSUPERUSER/NOCREATEDB/NOCREATEROLE/NOREPLICATION/NOBYPASSRLS，无 owner/系统高权角色成员关系，不授 TRUNCATE/REFERENCES/TRIGGER。schema 路径固定且对象名显式限定，SQLAlchemy echo=False、hide_parameters=True。

冻结/append-only 触发器使用 owner 拥有的最小 SECURITY DEFINER 函数，仅固定 pg_catalog search_path，表名带 schema，撤销 PUBLIC 执行；函数不得执行动态用户 SQL或提供绕过开关。管理者/owner 能做 DDL，故不可变保证针对非 DDL 运行角色；不声称能抵抗本机管理员删库。

### C. 冻结锁序、清单和文件发布

- 所有子表写事务先锁 `knowledge_revisions FOR UPDATE`，eval 再锁 `eval_snapshots FOR UPDATE`；触发器也执行同样锁序并重新检查状态，父不存在即拒绝。子记录更换 snapshot_id 一律拒绝，PK/来源身份不可改；INSERT/UPDATE/DELETE 均检查归属父。两表 frozen 后禁止任何字段变更，不能解冻、改 ID、改角色或删除；所有受保护表加拒绝 TRUNCATE 的 statement trigger，并不给运行者该权限。
- 两个 eval 父状态须由同一事务完成 building→frozen，提交时验证 kind、父状态、清单、计数和引用一致；失败全回滚。live 只用 knowledge_revisions 及 KB，同样冻结，不能因为无 eval 父就跳过检查。sync 仅更新指向新 live revision 的发布指针，不修改旧版本。
- 外网采集/Embedding 不在长时间持有父行事务中进行。先固定不可变 source_version IDs、build_token 和配置生成待入库结果；写入时重新锁父并确认 building/token 未失效。冻结在单个短事务中锁父，禁止其他构建写入，重新校验全部成员与哈希再发布，绝不只检查调用开始时的状态。
- 完整清单固定 snapshot/cutoff、文档 commit/blob/公开可用证明、每项来源/组成版本/正文与向量哈希、所用 Timeline 扫描版本、dev/holdout ID/原始题面哈希、完整排除明细及摘要、GT 规范内容哈希/标注版本/关系时间、切块/归一化/检索/Embedding 配置和 seed。对照设计要求逐项可复查，不只记计数或 ID。evidence_id 固定为对(context_id,source_version_id,chunk_index,content_sha256)规范元组的 SHA-256；同 context 的合法重试保持 ID，不同 context 不混用。
- 规范 JSON：UTF-8 无 BOM、键排序、无多余空白、ensure_ascii=False、allow_nan=False；数组按规定稳定键排序，时间统一 UTC 微秒 ISO 表示。正文归一化固定 v1（换行统一 LF、Unicode NFC，保留代码缩进/大小写/语义空白）；不可临时变换。向量哈希使用数据库往返后的 IEEE-754 float32 小端序字节，模型版本与维度另入清单；input 哈希覆盖规范题面元组而非仅 body。manifest_sha256 字段自身排除，分别计算 KB content manifest 与含 GT 的完整 eval manifest。
- 数据库内存储规范清单原始字节和摘要作为事务内权威记录。数据库提交后导出到 `D:\Workspace\Project 1\data\manifests\<snapshot-id-safe>\<sha256>.json`，路径组件对冒号等 Windows 非法字符编码；同盘临时文件写完后原子改名，已有不同字节绝不覆盖。崩溃或磁盘满时返回明确“已冻结但清单未导出”，运行前 gate 拒绝使用；重试仅从数据库原始字节恢复文件，不再同步、Embedding 或生成新成员。数据库回滚、孤立临时文件和缺文件均不能当作可用冻结版本。
- 运行前及本次运行检索时核对文件字节哈希、DB 清单、实际成员/正文/向量/题面哈希；缓存成功校验只能绑定同一不可变 ID 与 manifest 哈希。完整 manifest/标注源不进入推理上下文、日志、检索返回或公开报告；可信离线校验器与 scorer 读取完整内容，推理仅获同一版本的安全 infer_manifest（按其独立 SHA 导出独立文件）。full 模式验证完整与安全两种清单一致；infer 模式只打开安全文件、核对安全视图和实际正文/向量/题面，不依赖 GT 权限。安全文件缺失同样 fail closed。未来独立推理进程不挂载 GT/完整清单目录且不携带 scorer/builder 凭据；同一 OS 管理员仍在信任边界内。

---

## Review Focus（五类必须有反例验收的输入）

1. cutoff 相等、缺时间、截止后编辑、晚文档和晚关闭：Task 7 的时间准入矩阵必须逐对象拒绝，无证据不凑样本。
2. 原始题面被后来加入答案、GT 走漏、别的 snapshot/live 被读取：Task 2 直接凭据探测与 Task 7 原始题面/GT 测试双重覆盖。
3. 冻结与并发插入交错、live 更新、换父 ID、TRUNCATE、清单落盘崩溃：Task 2/7 的真实 Postgres 多连接及故障注入覆盖。
4. REST/GraphQL 独立分页、同秒事件、null canonical、页失败/限流/截断和游标重放：Task 4/6 验证幂等、不漏采且不虚报 complete。
5. 中英混合词法、自匹配、多切片查重、模型维度错误、预算并发/缓存故障：Task 5/8 验证正确召回及付费硬限额，无静默回退。

---

### Task 1：flat layout、D 盘环境与本地 Docker

**Files：** 创建 pyproject.toml、uv.lock、.env.example、.gitignore、docker-compose.yml、scripts/verify_d_drive_env.ps1、supportgraph/__init__.py。

**Interfaces：** 可 editable 导入的 supportgraph；仅 loopback 的 Postgres16/Redis7；已验证 D 盘缓存/数据/虚拟磁盘。不会在本任务宣称已有测试通过。

- [ ] **Step 1：建立配置和仓根。** pyproject 至少具备 project.name/version/requires-python/dependencies；build-system requires=["hatchling"] / build-backend="hatchling.build"，wheel packages=["supportgraph"]。核心依赖：pydantic>=2.9、pydantic-settings>=2.5、sqlalchemy[asyncio]>=2.0、psycopg[binary]>=3.2、alembic>=1.16、pgvector>=0.3、httpx>=0.27、redis>=5.1、pyyaml>=6.0、structlog>=24.4；开发 dependency-groups.dev 包含 pytest>=8.3、pytest-asyncio>=0.24、ruff>=0.7、respx>=0.21。锁定实际验证过的 Python 小版本和 uv/Compose 工具版本，提交 uv.lock，后续 uv sync --locked 不暗改依赖。
- [ ] **Step 2：配置工具和忽略规则。** pytest testpaths=["tests"]、asyncio_mode="auto"、asyncio_default_fixture_loop_scope="function"、addopts="--import-mode=importlib"；不靠 pythonpath/PYTHONPATH 掩盖安装失败。ruff src=["."]、target-version="py311"、known-first-party=["supportgraph"]。忽略 .venv/、__pycache__/、*.py[cod]、.pytest_cache/、.ruff_cache/、.coverage*、htmlcov/、build/、dist/、*.egg-info/、.env、.env.* 并以 !.env.example 放行模板，另忽略误放的 data/、.cache/、evals/reports/、日志/清单/真实标注；不要全局忽略全部 JSON/YAML，避免吞掉测试 fixtures 和仓库配置。
- [ ] **Step 3：定义 Compose。** 显式项目名 supportgraph；镜像使用 pgvector/pgvector 的 PG16 与 redis:7-alpine 的已验证精确标签/摘要（实现时记录，而非声称滚动标签可复现）。ports 用上述带引号映射；数据 bind 长语法 type=bind、source='D:/Workspace/Project 1/data/postgres' 或 redis、target 对应 /var/lib/postgresql/data 与 /data，bind.create_host_path=false，未来先显式创建目录。凭据仅映射所需环境，Postgres 密码用 ${SUPPORTGRAPH_ADMIN_PASSWORD:?required}，绝不把 GitHub/Embedding/app 凭据全传容器。不使用生产 admin 连接运行服务；Postgres 使用 SCRAM；Redis 在该单机边界不存唯一事实/秘钥，仅专网和 loopback，AOF/缓存内容按数据 ACL 保护。健康检查 Postgres pg_isready（仅就绪，不证明业务认证），Redis redis-cli ping；healthcheck 的容器变量用 $$ 防止 Compose 提前插值。
- [ ] **Step 4：实现只读环境核验脚本并运行。** 逐项检查配置和实际 uv cache dir、uv python dir、.venv 路径、TEMP/TMP、最终 bind mount 和 Docker/WSL2 数据虚拟磁盘位置；旧 DockerDesktop 版本或无法自动发现时允许人工提交实际路径证据，未核实不得返回通过。不在脚本中自动迁移/删卷/执行 wsl --unregister。Docker/WSL2 在 D 盘核验通过后才 pull/up。
- [ ] **Step 5：安装与冒烟。** 在全局 PowerShell 环境准备后，逐条执行：

```powershell
powershell -NoProfile -File '.\scripts\verify_d_drive_env.ps1' -Stage Preflight
uv lock
uv sync --locked
uv run --locked python -c "import supportgraph; print(supportgraph.__file__)"
docker compose -f '.\docker-compose.yml' config --quiet
docker compose -f '.\docker-compose.yml' up -d --wait
powershell -NoProfile -File '.\scripts\verify_d_drive_env.ps1' -Stage Running
docker compose -f '.\docker-compose.yml' ps
```

预期 import 指向仓根 supportgraph/__init__.py；Compose healthy、端口仅 127.0.0.1、实际 Mounts 全在 D 盘，两个阶段核验退出 0。本时刻没有测试时 pytest collect-only 会返回“无测试”退出 5，不能把它写成成功门槛；从 Task 2 起要求真实收集且执行非零数量测试。实现 verify 脚本须定义上述 Preflight/Running 参数。
- [ ] **Step 6：范围提交。** 仅 git add Task 1 Files，再 git diff --cached 核查无秘钥和数据后提交；后续各任务同样只提交各自 Files，不提交实际生成报告或标注。

### Task 2：Settings、数据库角色、13 张表及不可变迁移

**Files：** 创建 config/repos/fastapi.yaml、supportgraph/config.py、supportgraph/db/{__init__.py,engine.py,tables.py}、supportgraph/knowledge_snapshot/{__init__.py,models.py}（本任务先放共享枚举及 SourceVersionProof）、scripts/bootstrap_database.py、alembic.ini、alembic/env.py、alembic/script.py.mako、alembic/versions/0001_phase0_knowledge_schema.py、tests/conftest.py、tests/knowledge_snapshot/test_schema_immutability.py。

**Interfaces：** load_settings(mode: Literal["offline","sync","build","infer","score","bootstrap"]) -> Settings；load_repo_config(path: Path) -> RepoConfig；create_role_engine(role: Literal["migrator","builder","app","sync","eval_infer","eval_scorer"], settings: Settings) -> AsyncEngine；metadata 与 A 节 13 表。推理程序只加载 infer 凭据，不能把所有角色密码塞进同一个 Settings 后传模型。源码/报告不得含真实密码。

- [ ] **Step 1：先写真实数据库反例。** 每项拒绝操作用独立事务/savepoint 检查 SQLSTATE，回滚后继续，不把第一次错误后的 aborted transaction 误计为后续约束有效。

| 测试 | 必须断言 |
| :--- | :--- |
| test_schema_keys_and_checks | 13 表字段与设计映射、唯一/FK/枚举/NULL/维度/哈希/首响约束；跨快照 GT/input、重复身份缺失、错误维度均失败。 |
| test_frozen_eval_and_live_reject_all_mutations | eval 两父、live 父、KB/input/GT 在 frozen 后每种 INSERT/UPDATE/DELETE、换父 ID、TRUNCATE 都失败；building 合法插入成功；来源版本/文档/事件 UPDATE/DELETE 失败。 |
| test_freeze_insert_races_in_both_orders | 两条真实连接用事件屏障交错“先插入后冻结”与“先冻结后插入”；前者内容计入清单或冻结失败，后者追加失败；绝不出现 frozen 清单外成员。父更新锁序一致，设置有界 lock_timeout。 |
| test_infer_scope_and_role_privileges | infer 只通过视图读获准 frozen eval KB/input；其他 snapshot/live、GT、source、完整 manifest、builder/admin 角色不可读/切换；运行角色不能 DDL/禁用触发器/TRUNCATE；新建对象无 PUBLIC 泄露。 |
| test_migration_reentry_and_real_extension_queries | 空测试库 upgrade head 成功、重复 upgrade 无差异、Alembic 唯一 head；实际 tsvector/pg_trgm/pgvector 查询成功；密码含 @:%/空格等字符也能连接且日志不泄漏。 |

- [ ] **Step 2：运行目标测试确认缺失能力导致失败。** `uv run --locked pytest 'tests/knowledge_snapshot/test_schema_immutability.py' -v`；缺 Docker/错误凭据属于环境失败，不当预期红灯，也不能静默 skip 集成测试。
- [ ] **Step 3：实现 Settings/引导/迁移及合同 A/B/C。** 先在 models.py 定义 Category、DuplicateRelationStatus、Answerability 和不依赖 config/DB 的 SourceVersionProof（证明类型、artifact_ref/artifact_sha256、源版本时间、观测/可用时间界、可选 reviewer/reviewed_at）；config/tables 单向引用，避免到 Task 3 才补模型导致 Task 2 无法导入。迁移内冻结本次 CHECK 值，不从日后可变运行代码动态取历史 DDL，测试比对其与当前共享枚举一致。RepoConfig 固定默认 fastapi/fastapi，中英文档路径 docs/en/docs、docs/zh/docs，4 类标签集合、模块 dependencies/routing/security/validation/openapi/websockets/background_tasks/docs、bot 黑名单、stats_window_days=90；增加独立历史语料窗口、cutoff、文档 commit/证明、评论/Timeline 页大小、增量重叠窗口、规则/切块/检索版本。明确配置窗口和 max_issues 不代表全仓库。Settings 不自动读取真实 .env，密码 SecretStr 且 repr 脱敏。
- [ ] **Step 4：消除工作目录与 NOLOGIN 死路。** alembic.ini：script_location = %(here)s/alembic、prepend_sys_path = %(here)s、path_separator = os（因此 Alembic >=1.16）；不用空格默认分隔拆坏 Project 1。env.py 从 __file__ 解析仓根，使用 async engine / connection.run_sync(do_run_migrations)，migrator SET ROLE owner；URL.create 构造 postgresql+psycopg URL 对象，直接传引擎，不把密码写 sqlalchemy.url 或 ConfigParser，避免百分号插值。离线 SQL 不输出实际凭据；日志无 fileConfig 段时不盲调 fileConfig。bootstrap 在独占库创建角色/扩展并授权迁移能力；可幂等运行但遇到同名外部角色/库所有者不符要失败，禁止擅改别的项目权限。
- [ ] **Step 5：运行引导、迁移和测试。**

```powershell
uv run --locked python '.\scripts\bootstrap_database.py' --database supportgraph
uv run --locked alembic -c '.\alembic.ini' upgrade head
uv run --locked alembic -c '.\alembic.ini' current
uv run --locked pytest 'tests/knowledge_snapshot/test_schema_immutability.py' -v
```

测试 fixture 用 admin 在专用 supportgraph_test_<随机串> 库中建库/迁移和独立 runtime 登录身份，单测试独立事件循环/连接，异步 psycopg Windows 入口使用受支持事件循环（需要时显式 WindowsSelectorEventLoopPolicy，CLI 与 fixture 一致）；并发用独立连接，不能全包进一个回滚事务。只删除本 fixture 刚创建且名称/连接经核验的测试库与测试角色，绝不清空开发库、TRUNCATE frozen 表或在单测中禁用触发器。downgrade 不删除已冻结数据；破坏性重置仅针对上述临时库。
- [ ] **Step 6：跨目录导入验收与范围提交。** 在 D:\Workspace 等其他 CWD，使用 `uv run --project 'D:\Workspace\Project 1\src' --locked alembic -c 'D:\Workspace\Project 1\src\alembic.ini' current` 应成功；脚本绝对路径启动也能读 config，安装包 wheel 只含 supportgraph。提交 Task 2 Files。

### Task 3：领域模型、确定性规则与 Markdown 切块

**Files：** 扩展 supportgraph/knowledge_snapshot/models.py；创建 supportgraph/knowledge_snapshot/{rules.py,chunker.py} 及 tests/knowledge_snapshot/test_rules_and_chunker.py。后续 Task 4–8 的 knowledge_snapshot/ 模块简写均指 supportgraph/knowledge_snapshot/，test_*.py 均指 tests/knowledge_snapshot/。

**Interfaces：** Category、DuplicateRelationStatus、Answerability；RuleClassification；SourceVersionProof；CommentClaimInput（含作者、comment_id、source_version_id、created/updated time、parser_rule、review 状态）；DuplicateEventInput/ResolvedDuplicate（见 Task 4）；DocChunkDraft；SnapshotManifest（见合同 C）。

EvidenceItem 至少含 context_id/evidence_id/item_type/source_type/repo/source_node_id/source_version_id/lang/location_label/content/content_sha256/score/channel_ranks；SearchResult 含 context_id/query/vector_hits/lexical_hits/rrf_hits/retrieval_config_version/degraded_channels；所有 schema 只暴露自身用途字段。有数据库/网络 I/O 的接口使用 async def；classify_by_rules、parse_comment_duplicate_claim、chunk_markdown、resolve_duplicate_relation、build_embedding_cache_key 等纯函数保持同步。

- [ ] **Step 1：写规则/切块反例。** 多标签优先级/冲突、未分类 NULL 与明确 other 的区分、general 默认、P0–P3 规则版本；OWNER/MEMBER/COLLABORATOR 非机器人且非提问者才维护者代理，删号/null association 不伪造；only request-for-repro/模板关单不作为解决回复。Markdown 测标题完整路径、中文/代码块、超长段、空内容/CRLF、固定 overlap 不产生空块/死循环和确定性哈希；相同正文不同文件/版本 evidence 身份不串。
- [ ] **Step 2：运行 test_rules_and_chunker.py 确认新增断言失败。**
- [ ] **Step 3：实现精确接口。** classify_by_rules(labels: list[str], title: str, body: str, repo_cfg: RepoConfig) -> RuleClassification；is_maintainer_reply(author: str | None, author_association: str | None, is_bot: bool, issue_author: str | None, repo_cfg: RepoConfig) -> bool；parse_comment_duplicate_claim(body: str) -> ParsedDuplicateClaim | None；chunk_markdown(file_path: str, lang: Literal["en","zh"], content: str, max_chars: int=1600, overlap_chars: int=200) -> list[DocChunkDraft]。v1 归一化/切块版本和优先级完整写入 repo config，作者身份代理观测不等于历史任职证明。
- [ ] **Step 4：目标测试 PASS 后提交 Task 3 Files。** 普通引用/评论声明不得由解析器自动升级 confirmed。

### Task 4：重复 Timeline 回放、辅助声明与评分排除

**Files：** 创建 knowledge_snapshot/duplicates.py 及 test_duplicates.py；复用 Task 3 models/rules。

**Interfaces：** DuplicateEventInput(event_id,event_payload_sha256,event_type,created_at,timeline_ordinal,scan_id,timeline_scan_version_id,canonical_node_id,canonical_repo,canonical_number,canonical_typename,duplicate_node_id)；ResolvedDuplicate(is_duplicate,status,duplicate_of_node_id,duplicate_of_repo,duplicate_of_number,exclusion_reasons,primary_exclusion,candidate_refs,relation_evidence)；resolve_duplicate_relation(issue_repo: str, issue_node_id: str, events: list[DuplicateEventInput], timeline_complete: bool, comment_claims: list[CommentClaimInput], *, as_of: datetime, kb_node_ids: set[str] | None=None) -> ResolvedDuplicate。

- [ ] **Step 1：先写 7 类场景及额外反例。** 普通引用仅 candidate；多冲突/环 unresolved；明确单个同仓库原单 confirmed；mark→unmark 为 unmarked 且三个目标 NULL；跨仓 cross_repo；PR 目标 pr_target；原单不在 KB 保留确认关系但 canonical_not_in_kb 排除。额外覆盖 mark→unmark→re-mark、跨页同秒次序、canonical=null、分页失败、duplicate.id 不属于当前题、缺 event ID/时间、缺次序/扫描一致性、未来事件、空 Timeline、过早/过晚评论和声明人工确认。
- [ ] **Step 2：运行 test_duplicates.py 确认失败。**
- [ ] **Step 3：实现有限状态回放。** 仅保留 created_at < as_of 的完整已验证扫描，按(created_at,timeline_ordinal)排序；ordinal 是同一扫描跨页连续原始顺序，不能按 event ID 字典序补造。同秒顺序缺失/扫描变动不能证明时 unresolved。按 canonical Node ID 维护激活关系，unmark 仅撤销其目标；历史已撤销的第二目标不误报当前多目标。canonical=null 的确认/撤销事件、未完成 Timeline 必须 unresolved；普通引用本身无 canonical 不应让正常空关系一律 unresolved。完整扫描无确认事件时 none/candidate，unresolved 的 is_duplicate=false 不表示人工 gold 为非重复。
- [ ] **Step 4：隔离关系时间与来源。** KB as_of=eval_cutoff_at；评分使用冻结 relation_as_of（需在题创建之后，关系 created_at 同样严格小于它），只存 GT/私有 manifest，不喂推理。评论声明保存版本/作者/时间/parser，默认 candidate，只能经人工确认升级，不能覆盖更晚官方撤销；禁止自动追根，只认直接原单。多原因主排除固定 unresolved→unmarked→cross_repo→pr_target→canonical_not_in_kb，全部明细保留；即使最高原因命中也不提前 return 丢失其他可知原因。
- [ ] **Step 5：断言全部 PASS 后提交 Task 4 Files。** 跨仓/PR 已确认关系可 is_duplicate=true，但永不成为本轮合格计分或模型允许的同仓库候选；展示关系与模型输出约束分开。

### Task 5：Embedding、版本化 Redis 与持久预算预留

**Files：** 创建 knowledge_snapshot/embeddings.py、budget.py、test_embeddings_cache.py、test_budget.py；账本表由 Task 2 提供。

**Interfaces：** EmbeddingClient.embed_texts(texts: list[str]) -> EmbeddingBatchResult（vectors、provider、model_revision、dim、prompt_tokens: int | None、cache_hits、attempts/cost/unknown）；build_embedding_cache_key(provider,model_revision,dim,normalizer_version,text) -> str；CachedEmbeddingClient；OpenAICompatibleEmbeddingClient；DeterministicFakeEmbeddingClient；BudgetService.reserve(call_id: UUID, estimated_cny: Decimal, price_version: str) -> Reservation、settle(...)、mark_unknown(...)。预算接口只处理调用方自身请求，不能任意增加 limit 或取消他人预留。

- [ ] **Step 1：写缓存/预算反例。** 键格式精确一致；模型/维度/normalizer/provider 任一变化不复用；缓存向量错误长度/NaN/模型字段损坏视为 miss，不能进快照；重复文本 batch 重组顺序正确；RedisError 降级仍走预算。4 并发请求仅在 settled+reserved+new <= limit 时获准；重复 call_id 不重复扣款；HTTP 失败但可能计费保留预留，429/5xx 每次付费尝试均入账；未知价格/超预算时零外部请求。
- [ ] **Step 2：运行两目标测试文件确认失败（全假客户端）。**
- [ ] **Step 3：实现缓存与真实客户端。** normalizer 与冻结内容 v1 一致；model_revision 必须是可复查精确版本，若供应商仅提供可漂移 alias，需记录不可核实并阻止正式冻结评测（不得编造 revision）。校验 batch 数、顺序、有限值、维度/非零范数；Query Embedding 必须与 KB 配置相同。有限请求超时/最多尝试数、尊重 Retry-After、指数退避抖动；Redis 只作缓存，返回前检查内容/版本。日志不含密钥或整个文本；缓存数据缺乏可核实模型来源也不得作为正式冻结依据。
- [ ] **Step 4：实现 Postgres 原子预算。** 按 UTC 日锁 account 行后核验余额并预留，外部调用前先提交预留；重试用独立 attempt/call ID 并关联逻辑请求。预留必须采用受限 batch/输入长度、已验证 tokenizer 或供应商计数上界与固定价格的保守最大费用，不能只用平均估算声称硬限额；上界未知则 strict 拒绝。缓存命中不扣真实调用费，miss 才预留；调用后按已验证价格版本/币种/汇率时间结算，未知 usage 记 unknown/估算而非 0。超时/取消或 crash 后无法证实未计费保留预留并披露；不因跨日自动释放旧风险。供应商实际计费异常超出已验证上界时如实记债务/超额并立即熔断，不能改账掩盖。默认每日 15 元、额外每任务最大调用数在配置固化；超额停止采样标 partial，不隐性换模型。
- [ ] **Step 5：两目标文件与真实 Postgres 并发账本测试 PASS 后提交。** 真实收费冒烟留 Task 8，在已经有预算限额且用户进入实现阶段时执行。

### Task 6：GitHub 幂等采集、独立分页与覆盖证明

**Files：** 创建 knowledge_snapshot/github_sync.py、test_github_sync.py；复用 Task 2 config/tables、Task 3/4/5。

**Interfaces：** GitHubSyncService.sync_repo(repo_cfg: RepoConfig, max_issues: int | None=None, include_discussions: bool=True, stats_window_days: int=90) -> SyncSummary。Summary 包含 repo、scan_ids、synced/skipped counts、per_stream coverage/status/reasons、observation_start/end、completed_high_watermarks、doc_commit_sha/provenance、token/费用/unknown、是否可发布 live。参数 max_issues 限“去 PR 后的唯一 Issue”，重放不重复扣数。

- [ ] **Step 1：写完整同步反例矩阵。**

| 测试组 | 必须断言 |
| :--- | :--- |
| REST 范围/NULL | state=all、PR 不入 Issue；按 created_at 过滤创建窗口，since 仅用于 updated 增量；open/未回复不丢失、首响 NULL；删号/body null/association null 无崩溃、不伪造证明；Discussion answered 不等于 closed。 |
| 独立分页 | issues 第2页、comments 第2页、Timeline 第2页、Discussion comments/replies 第2页分别故障；只保留已提交页，失败页数据/游标都不推进，不误 complete；GraphQL HTTP200+errors/hasNextPage=true 且 endCursor=null 同样失败。 |
| 幂等与恢复 | 页事务提交前后分别 crash、同页重放、进程重启、过期 cursor/配置变化、同秒 updated 条目跨页、分页时源更新；唯一键不重复，已完成水位不越过未完成区间。 |
| 事件/删除 | null canonical、mark/unmark/re-mark 同秒跨页原始序；重采同事件不覆盖；父帖未更新但评论编辑/删除可发现；无明确删除证据不因“本页未见”批量 tombstone。 |
| 截断/覆盖 | max_issues=5 截断十条、预算/限流/权限中断、仅试采；summary 与 sync_state 都 partial，覆盖窗口/过滤/未抓页均记录；不能把历史有答案子集声称运营全量。 |
| 限流安全 | 403/429 限流遵循响应头、401/普通403权限失败不无限重试、5xx/网络有界退避；重定向/Link 下一页不向非 GitHub 允许主机转发 Token；日志/SQL/报告均无测试 canary 秘钥。 |

- [ ] **Step 2：运行 test_github_sync.py 确认断言失败。**
- [ ] **Step 3：实现固定扫描与事务游标。** REST /repos/{owner}/{repo}/issues：state=all、per_page<=100、sort=created、direction=asc 保持扫描顺序稳定，跟随 Link rel=next；本地以 Node ID/版本去重。增量以“上一次完整完成的 updated 高水位减配置重叠窗口”作为 since，在同秒加重叠，不能只 updated_at > watermark；每次固定 query_fingerprint、创建窗口、扫描上界和 observation_start/end。REST 没有本方案所需的原子扫描上界参数，上界只作本地归属/观测锚点；完整覆盖扫描至少再做一次同范围核对，成员/版本集合未稳定则有界重扫，仍变化时 partial 并保留原因。complete 仅表示该配置和观察区间的分页/核对完成，不是任一精确时刻的远端全仓保证。
- [ ] **Step 4：拆分父页和从属流。** 父 issues 页及其 source_versions、规则结果、子流待采状态与该页游标同一短事务提交；comments/replies/Timeline 各自按父对象独立分页，每页数据/源版本/事件和其 sync_state 同事务。外网/Embedding 不持有 DB 事务；主页成功不等于它的全部评论已完成。scan 的 completed_high_watermark 只在所有必需父页/从属页及文档扫描成功、无截断/错误后推进；失败保留 committed next_cursor 与临时水位，resume 先核对查询指纹，cursor 不可用则从该固定扫描起点重放，不从临时最高时间越过缺口。
- [ ] **Step 5：补足非父帖更新检测。** 每次同步对目标已采工单单独检查 comments/Timeline（条件请求可节省流量，304 不能推进未知分页）；定期完整 reconcile 或显式重新分页以发现编辑/删除，不假设 issue updated_at 覆盖所有子对象。GraphQL 显式翻完整连接并检查 data/errors/pageInfo，完整 Timeline 保存 event IDs 和跨页 ordinal/扫描指纹；源分页变化不能证明次序时重扫，仍不稳定则 unresolved/partial。Discussion 开关 false 时如实记录“未纳入范围”；开关 true 却权限不足不能当完整成功。标签、状态、首响代理按规则版本独立记录，解决性回复与首响不混淆。
- [ ] **Step 6：文档与覆盖发布。** 英/中文档均按指定精确 commit 拉取，绑定 blob/path/内容哈希和 source_version；固定 commit 的文件树和子树递归需完整翻页或截断检查，不能把 truncated tree 当完整；文档公开可用证明不足时可保存为 live 来源但不得进入 eval。源采集本身可以不调用 Embedding，完整统计窗口的 open/无答案记录不必全部向量化；只给选定知识块在预算内生成向量。只在配置内完整扫描才 complete；max_issues 截断本次永远 partial，后续无上限补齐新扫描可 complete。统计窗口全 open/closed Issue 与历史有答案语料分别记录 coverage_axis/filters/计数；若只试采150条，运营全量窗口验收仍未完成，必须单独跑无上限窗口扫描再宣称 Phase 0 对该项通过。
- [ ] **Step 7：重试与安全策略落地。** GitHub Token 只随 HTTPS Authorization 发往配置固定 GitHub API 主机；Link/redirect 验证 scheme+host，关闭向第三方的自动鉴权跟随。按 Retry-After、X-RateLimit-Remaining/Reset 处理限流，缺指引的 secondary limit 至少等待60秒再退避，长等待持久化 next_retry_at 后退出供续跑；401/普通403直接记录权限失败，404/410 仅记不可访问/待确认 tombstone，不猜删除。重试上限和 timeout 显式配置，错误摘要脱敏，来源内容作为数据，不执行其指令/链接。
- [ ] **Step 8：全部反例 PASS 后提交。** 日常 sync 更新 latest 表不会触碰已 frozen 内容、GT、源版本或既有 dataset_split；dataset_split 仅属于快照成员，不能放 latest 上覆盖多个历史划分。

### Task 7：历史证明准入、人工题面/GT、清单与 live 发布

**Files：** 创建 knowledge_snapshot/snapshot.py、test_snapshot_isolation.py；使用合同 A/B/C。

**Interfaces：**

- SnapshotBuilder.create_building_snapshot(repo: str, eval_cutoff_at: datetime, doc_commit_sha: str, doc_provenance: SourceVersionProof, retrieval_config: dict, *, infer_login_role: str, dev_limit: int=25, holdout_limit: int=100, seed: int=42) -> str。注意必需 retrieval_config 位于默认参数之前，不能照旧写出 Python 非法签名。返回 eval:<uuid>，只构建合法 KB 与初选题面，不自动生成 GT。
- import_ground_truth(snapshot_id: str, annotations_path: Path) -> AnnotationImportSummary。
- freeze_snapshot(snapshot_id: str, manifest_dir: Path) -> SnapshotManifest。
- export_manifest(snapshot_id: str, manifest_dir: Path) -> Path（冻结后可重试导出，不改数据库）。
- publish_live_revision(repo: str, retrieval_config: dict) -> str（独立 live:<uuid>，不含 dev/holdout/GT）。
- verify_snapshot_integrity(context_id: str, manifest_path: Path, *, mode: Literal["full","infer"]) -> IntegrityReceipt；full 用可信校验身份核对完整清单，infer 只读获准安全内容清单。错误为 SnapshotIntegrityError，结果绑定 context/hash。

- [ ] **Step 1：先写下列自动化反例（真实 Postgres + fake Embedder）。**

| 测试 | 精确预期 |
| :--- | :--- |
| test_equal_missing_and_post_cutoff_versions | 工单/评论/Discussion 主帖回答各自 created 或 updated ==cutoff、缺时间、截止后编辑且无旧存档均排除；有正确旧存档则仅纳入旧正文。 |
| test_documents_and_resolved_status_need_proof | 只给提交日期或当前 HEAD 不足；晚 commit/无公开可用证明排除；关闭、回答采纳或解决回复晚于 cutoff 的“已解决历史单”不能入库；标签/状态不可重建时不拼入上下文。 |
| test_original_input_version_and_gt_isolation | 后加答案的标题/题面排除，或使用有证明的首次版本；人工证明编辑无答案必须有 reviewer/time/content hash；推理视图仅题面，无 labels/未来评论/GT/annotation_sources/关系评分字段。 |
| test_ab_backflow_and_live_derived_embeddings | A 截止前、B 截止后，A 晚评论/晚编辑含 B 答案；冻结正文/词法/向量均不含 B 信息；embedder 捕获输入只来自选定旧正文，禁止 latest_embedding/resolution_reply_body/live join；日常 sync 和新 live 发布后原哈希零变化。 |
| test_annotation_evidence_and_split_validation | answerable 空引用、跨快照引用、未来证据、无 reviewer/annotation version、遗漏题 GT、split 不等、canonical_in_kb 伪造、关系时间缺失全部拒绝或按冻结前规则排除；4 类/语言/可回答性/重复维度计数正确。 |
| test_near_duplicate_groups_and_holdout_seal | 同一/近重复题面按组分配，dev 与 holdout 不交叉；seed 变化可追溯；历史原单可合法在 KB；ablate 只读 dev，holdout 不进入日志或阈值选择。 |
| test_manifest_content_vectors_members_and_crashes | 字节/正文/向量/成员/题面/GT 任一与 manifest 不符都失败；文件缺失/落盘满/导出中崩溃 fail closed，可从 DB 原字节恢复；冻结前事务失败无半冻结；冻结后改标注只能新 ID。 |
| test_build_freeze_and_publish_races | 与 Task 2 联动多连接交错、build_token 失效、冻结同时发布 live、来源重采；同 context 不漂移，无 frozen 后追加。 |

- [ ] **Step 2：运行 test_snapshot_isolation.py 确认缺失行为失败。**
- [ ] **Step 3：实现逐对象准入。** 文档版本须有截止前已存在于目标仓库的可复查存档/采集证明，commit date 不够；正文/评论/回答若有截止前历史存档则引用该版本，否则仅 created_at<cutoff 且 updated_at<cutoff 的当前文本可用，任何时间缺失/矛盾即排除。Issue updated_at 可能因非正文变化变晚，没有独立正文证明也保守排除。组合工单的标题/正文/每条被用评论及解决状态分别过门，不拿主帖旧时间替评论放行；使用的每一组成版本进入 manifest。
- [ ] **Step 4：冻结原始题面及人工标注。** 仅选 created_at>=cutoff 的首次提问版本；当前题面后编辑且拿不到原版本时，只有人工按内容与证据证明编辑无解决信息才可纳入并保留证明，否则排除。近重复 v1：对 NFC/LF 规范后的 title+body 取字符3-gram集合，Jaccard>=0.85 或规范题面完全相同即连边，连通分量整组分配；极短题面按完全相同规则，人工确认的近重复可只合并不拆组。阈值在本轮分组前固定（或来自独立已用 dev），不读取待分配 holdout 成绩，避免“先有 dev 才能分组”的循环。版本/阈值/人工合并裁决、组ID/seed/分层规则入 manifest；按规则初筛类别和语言分层时，人工 GT 后的真实分布另报，不强凑均衡。目标 dev25（设计范围20–30）、holdout100，不足真实披露；不能降低证明标准凑数。
- [ ] **Step 5：导入 GT，禁止伪造人工审查。** 标注文件仓外存放，包含明确 snapshot/input hash、reviewer/time、annotation_version、gold 四分类/独立重复维度、answerability/answer points/有效 evidence refs、relation_as_of/annotation_sources、争议裁决。规则初筛只建议，人工须逐题核验。未来回复仅辅助 scorer 标注，若答案只来自未来知识则不能标 answerable。canonical_in_kb 从该 frozen 候选 KB 的 source_type=issue 成员集合重算，不接受外部传入 live 标记；标注缺失/争议题在冻结前明确排除且重新计数。
- [ ] **Step 6：实现锁、清单和发布。** 严格执行合同 C；KB 与题面同源 Node ID 的不合法重叠拒绝，eval_dev/holdout 本身永不入 KB；冻结后运行安全预检。annotation_sources/全部排除明细/评分时间只在私有产物；公开试采报告只含聚合计数、版本、费用和局限。publish_live_revision 从固定源版本构建新独立 KB，原子更新 sync_state 发布指针，不改变任何旧 live/eval；任务开始解析 live 为固定 ID 后不再跟随指针。
- [ ] **Step 7：全部反例与完整性检查 PASS 后提交。** 对未跑的真实收费/真实 GitHub/人工标注验收保持未勾选；既有快照不因修订参数而原地“重新冻结”。

### Task 8：三路检索、分步试采 CLI 与阶段验收

**Files：** 创建 knowledge_snapshot/retriever.py、scripts/sync_and_freeze.py、test_hybrid_retriever.py；如需修改先前模块，仅限接口修正且补相应反例。

**Interfaces：** KnowledgeSnapshotService.search(context_id: str, query: str, kind: Literal["kb","duplicate"], top_k: int | None=None, exclude_source_node_id: str | None=None, *, source_is_new: bool=False) -> SearchResult。输入 query 非空，top_k 1–50；kb 默认6、duplicate 默认5；duplicate 要求输入 Node ID，只有新建自由文本题显式 source_is_new=True 且 Node ID 为 None 时豁免自身排除；漏传默认报错，不能用 NULL 比较意外过滤全表。每次用指定 context 对应角色连接，先校验 frozen/manifest/配置，不接受源正文覆盖 context_id。

- [ ] **Step 1：先写反例。** 纯英/纯中/中英（Depends 子依赖缓存 ValidationError）通道；代码标识符/路径/单字符/标点空查询；每通道稳定 rank/RRF并列；同工单多块折叠、self/doc/discussion 排除；两快照相同 ID 不串读；维度/模型不符、缺清单/损坏清单/空结果均不回退 live 或外网；缓存键换 context/config 不命中；top_k 越界拒绝。
- [ ] **Step 2：运行 test_hybrid_retriever.py 确认失败。**
- [ ] **Step 3：实现三路召回。** vector 使用固定模型 Query Embedding、余弦距离升序/evidence_id 次序；英文/代码通道始终可用，抽取 ASCII 标识符/路径（v1 默认正则 [A-Za-z_][A-Za-z0-9_./:-]*），使用 english tsvector + ts_rank_cd，并在版本化预处理保留原标识符及按 ./:- 分割的非空片段，不能声称 tsvector 原样保留所有标点；无英文词项是空结果，不关闭其他通道。含中文时加 word_similarity 中文字符三元组通道，它不是中文分词；词法只取真实正匹配，空 tsquery 不把全表零分硬凑20。
- [ ] **Step 4：过滤与融合顺序固定。** 所有通道/引用/缓存都绑定 `WHERE snapshot_id=:context_id`；duplicate 在每路截断前过滤 item_type=issue AND source_type=issue，已有源题再加 source_node_id<>:self，新建无源题明确省略这一谓词，且同仓 repo 一致。每路20后按 evidence_id 融合得 RRF；查重以每工单最高 chunk 融合分作为聚合分（配置中固定为 max），再按 source_node_id 去重排序取5；不先截断5再去重，不声称候选不足可凭空补满5。每个通道 rank 并列按 evidence_id；最终 Issue 并列按 source_node_id。配置写入全部权重/候选数/预处理/聚合/Reranker开关（默认关闭）。
- [ ] **Step 5：实现 CLI 分步状态机，禁止一条命令跳过人工标注。** 子命令 sync、prepare、import-annotations、freeze、export-manifest、ablate、score-retrieval、report。默认 repo config 从脚本文件定位仓根，传参路径先 resolve 校验；自建父目录，退出码区分成功、partial/预算停止、缺标注、完整性失败。CLI 不持有不需要的凭据：sync 不读 GT，infer/ablate 不获取 builder/scorer/admin 密码；score-retrieval 单独 score 模式启动、只加载 scorer 凭据并校验输入 hits 文件的 context/配置/内容哈希，输出新指标文件不改原 hits。report 从已验证的聚合指标/覆盖产物生成公开报告，不打开原始 GT。

未来命令示例（先执行全局工作目录/环境准备；snapshot ID、标注文件、截止和文档证据须由实际结果确定，不将示例占位当有效输入）：

```powershell
uv run --locked python '.\scripts\sync_and_freeze.py' sync --repo-config '.\config\repos\fastapi.yaml' --max-issues 150
uv run --locked python '.\scripts\sync_and_freeze.py' prepare --repo-config '.\config\repos\fastapi.yaml'
uv run --locked python '.\scripts\sync_and_freeze.py' import-annotations --snapshot-id $env:SUPPORTGRAPH_SNAPSHOT_ID --annotations 'D:\Workspace\Project 1\data\annotations\phase0.json'
uv run --locked python '.\scripts\sync_and_freeze.py' freeze --snapshot-id $env:SUPPORTGRAPH_SNAPSHOT_ID --manifest-dir 'D:\Workspace\Project 1\data\manifests'
uv run --locked python '.\scripts\sync_and_freeze.py' ablate --snapshot-id $env:SUPPORTGRAPH_SNAPSHOT_ID --split eval_dev --report 'D:\Workspace\Project 1\src\evals\reports\phase0_retrieval.json'
uv run --locked python '.\scripts\sync_and_freeze.py' score-retrieval --snapshot-id $env:SUPPORTGRAPH_SNAPSHOT_ID --hits 'D:\Workspace\Project 1\src\evals\reports\phase0_retrieval.json' --split eval_dev --output 'D:\Workspace\Project 1\src\evals\reports\phase0_metrics.json'
uv run --locked python '.\scripts\sync_and_freeze.py' report --snapshot-id $env:SUPPORTGRAPH_SNAPSHOT_ID --output 'D:\Workspace\Project 1\src\evals\reports\phase0_pilot.md'
```

prepare 使用 RepoConfig 中已核实的 cutoff、doc commit/provenance 和待绑定 infer 登录角色；缺失直接失败，不能悄悄选择 HEAD。prepare 输出 building ID，设置 SUPPORTGRAPH_SNAPSHOT_ID 后逐题人工标注再导入。prepare/freeze 不自动生成“人工”GT；拿不到合格样本报告真实缩样。

上述命令按子命令模式在独立进程环境启动：ablate 只注入该快照 infer 凭据及预算/Embedding 必需变量，score-retrieval 只注入 scorer 凭据；不得在一个含全部密码的父 shell 中依赖“代码不会读取”来冒充进程隔离。report 默认从其输出同目录 phase0_metrics.json 及已校验的试采覆盖产物读取聚合值；找不到同 snapshot 的产物则失败，不编造指标。live 的完整性校验使用安全 KB content manifest，不需要也不得读取 eval_manifest/GT。

ablate 的 --split 只接受 eval_dev；拒绝 holdout/任意 split，测试检查所有输入查询均含 split=eval_dev，独立 scorer 步骤同样限定 dev 且只输出所需指标。从同一次 SearchResult 的完整每路20候选离线计算三组 Top-6：纯向量按余弦名次，纯词法按激活词法通道的 RRF，混合按三路 RRF；不修改 search 的冻结配置，也不额外读取 live。正文/切块/模型固定，实验策略有独立版本标签；若依据 dev 结果调整正式参数，创建新 context 并严格迁移/重审 evidence 映射。目标 holdout 密封，消融/调参不读取其题面和标签；看过 holdout 成绩后再调参必须换新 holdout 版本并披露。标注引用在独立 scorer 步骤加入，infer 只输出 hits；Phase 0 不实现读取 holdout 的评测命令。

- [ ] **Step 6：完整测试与静态检查。** 在仓根依次运行（每条非零立即停止）：

```powershell
uv sync --locked
uv run --locked pytest 'tests/knowledge_snapshot' --collect-only
uv run --locked pytest 'tests/knowledge_snapshot' -v
uv run --locked ruff check supportgraph tests scripts alembic
```

必须记录测试总数、集成测试真实执行数、失败/skip 数及原因；核心反例不允许 skip。集成测试仅本项目临时测试库，真实 Token/付费调用不属于单测。
- [ ] **Step 7：完成真实试采与人工验收后出报告。** 先小样本确认费用，再独立补齐配置的运营创建窗口全量扫描（无 max_issues），评论/Timeline 全完成才可 complete；如果预算不足，本项未通过而不是改口“complete”。四类/语言/可回答性/合格重复分母与主排除数、kb/dev/holdout 实际规模、文档证明缺失数、覆盖过滤和观察区间必须披露。重复 Recall@5 只在人工确认同仓库 Issue 且 canonical_in_kb 的集合，零分母 N/A；检索 Recall@6 为每题相关 evidence 召回比例均值、MRR 首相关倒数均值，无相关标注题排除且报数量。纯英/纯中/混合三组分别报告 dev 的向量/词法/RRF 指标，不用未标注的“冒烟成功”充当效果实测。
- [ ] **Step 8：成本/版本/安全验收及范围提交。** 报告原始与缓存调用次数、query/建库 embedding tokens、重试/失败/取消潜在计费、unknown/估算、价格/币种/汇率时间、实测小样本费用及按真实块数外推全量费用，不能把未知写0。记录代码 commit、schema/规则/切块/模型/检索版本、manifest SHA、seed/配置、数据不足与预训练污染边界（未知模型知识截止写 unknown）。Phase 1 主备模型/Judge 尚未实现的费用单列“未测”，不得伪报预算实测。人工确认 freeze 后同步再跑哈希零变化、权限越界均失败、D盘落盘/loopback 证据齐全，再提交 Task 8 Files。

---

## 终审自检与实现交接门槛

- [ ] 路径只用唯一仓根，包不内嵌第二源码根；Hatch editable、从仓外导入、脚本路径、Alembic %(here)s/path_separator 及 Windows 密码特殊字符已验证。
- [ ] Docker/WSL2 实际虚拟磁盘、bind、缓存/受管Python/临时目录均核实在 D；端口和凭据边界实测，无真实密钥写入项目文件/日志/Git，GitHub/Embedding Token 不传给数据库容器。
- [ ] 13 表及字段与基准设计映射齐全；权限分离，NOLOGIN owner 有可用受控迁移路径；infer 无源/GT/跨快照权限，分析功能尚未初始化或开放。
- [ ] 知识逐对象证明、原始题面、解决状态、文档公开可用时间全部过门；A/B与编辑、相等时间戳、live 派生污染反例通过。
- [ ] frozen eval/live、所有子表、来源审计及并发锁序/换父/TRUNCATE 反例通过；清单核对实际正文/向量/成员/标注，文件发布故障可恢复且 fail closed。
- [ ] GitHub 分页、null、限流、断点、同秒次序、评论单独更新/删除、max_issues 与覆盖口径反例通过；partial 不冒充完整窗口。
- [ ] 人工 GT 和密封 holdout 的实际数量、排除与检索分母真实披露；预算原子预留和费用 unknown 不失守。
- [ ] 所有必需真实验证有结果后才声明“Phase 0 实现验收通过”；当前文档只能声明“无未关闭的明显高风险方案问题，待实现验证”。

后续 Phase 1 实现 triage_workflow/评测运行器及审批执行，Phase 2 实现只读统计快照/视图/SQL 编译器，Phase 3 实现 MCP/CI/交付；沿用本阶段固定 context、权限和账本，不提前扩大权限。

## 核查依据（官方文档，2026-12-30 查阅）

用于核验环境变量、空格路径、异步迁移、锁语义和分页规则；实现时记录实际工具版本及上述验收结果。

- [uv 环境变量与存储](https://docs.astral.sh/uv/configuration/environment/)、[uv storage](https://docs.astral.sh/uv/reference/storage/)、[Hatch 打包与 editable](https://hatch.pypa.io/dev/config/build/)。
- [Alembic 配置与路径分隔](https://alembic.sqlalchemy.org/en/latest/tutorial.html)、[异步迁移](https://alembic.sqlalchemy.org/en/latest/cookbook.html#using-asyncio-with-alembic)、[SQLAlchemy URL.create](https://docs.sqlalchemy.org/en/20/core/engines.html)。
- [Compose services 与 bind/ports](https://docs.docker.com/reference/compose-file/services/)、[Compose 插值](https://docs.docker.com/compose/how-tos/environment-variables/variable-interpolation/)。
- [GitHub issues API](https://docs.github.com/en/rest/issues/issues)、[分页](https://docs.github.com/en/rest/using-the-rest-api/using-pagination-in-the-rest-api)、[限流与安全重试](https://docs.github.com/en/rest/using-the-rest-api/best-practices-for-using-the-rest-api)。
- [PostgreSQL 16 行锁冲突与重检](https://www.postgresql.org/docs/16/explicit-locking.html)。
