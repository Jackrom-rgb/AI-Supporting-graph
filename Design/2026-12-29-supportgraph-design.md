# SupportGraph 项目设计说明书

> **一句话介绍**：一个用真实软件工单数据驱动的「AI 智能客服分诊 + 企业知识库问答 + 安全业务数据分析」工程化多智能体系统。  
> **文档状态**：第二轮独立审查定稿；规格层面已闭环首轮 7 项 P1、3 项 P2 及本轮高优先级发现。实现与实测验收尚待开发阶段执行，不能把本状态视为代码已验证。  
> **日期**：2026-12-29  
> **项目定位**：纯简历与工程能力代表作（本地开发环境运行，不做商业售卖、无固定月租成本）  
> **适用岗位**：外企 AI 应用 / 智能体工程师（主目标）+ 国内中小私企 AI 应用 / 智能体后端工程师（兜底目标）  
> **代码仓库规划路径**：`D:\Workspace\Project 1\supportgraph`

---

## 第一部分：项目定位与核心场景

### 1. 为什么要做这个项目？
很多 AI 简历项目容易踩两个坑：
1. 做成“本地上传 PDF 聊天机器人”，同质化严重，难以体现后端工程与可靠性设计；
2. 模拟“电商客服/订单系统”，但数据全凭编造，既无法构建可信的离线评测基准，也无法验证复杂真实长尾问题。

本项目用 Python + FastAPI + LangGraph 展示以下 **4 类业务能力**：
- **自动分拣与回复用户工单**：在真正对外发送前引入严格的人工审批与防重发机制，避免 AI 越权承诺或误发；
- **企业知识库可验证问答**：结合语义与词法检索，强制结构化输出证据与原文引用，并区分“来源存在”与“证据支持结论”；
- **自然语言只读业务统计（Text-to-SQL）**：在统计视图、AST 白名单和数据库最小权限三重护栏下查询真实业务指标，且透明披露统计口径；
- **办公通知与标准工具接口（MCP）**：支持飞书/测试仓库等受信目标的安全演练与推送，并向 Cursor / Claude Desktop 暴露标准工具协议。

**本项目的核心数据策略**：  
默认采用知名开源框架 **FastAPI（`fastapi/fastapi`）** 的真实 GitHub 历史工单（Issues）、可选 Q&A Discussions 以及官方中英文文档作为真实业务语料（支持通过**仓库配置文件**切换至其他公开 GitHub 仓库，需配套提供文档路径、标签映射与模块词典，并非仅替换仓库名即可开箱即用）：
- **公开真实数据**：使用 GitHub 个人令牌调用官方 REST + GraphQL API；保留来源与仓库许可证，遵守 API 配额。公开数据不等于没有许可条件；模型、Embedding 调用费用另计。
- **可复现的离线评测体系**：通过**时间快照冻结**、**重复关系强证据筛选**与**人工复核标注**构建不可变开发集（`eval_dev`，用于调参的评测集）与留出测试集（`eval_holdout`，用于最终打分的正式测试集），客观衡量分类、查重、引用忠实度、答案要点对齐与 SQL 结果正确率。

---

### 2. 系统核心场景（5 个完整使用闭环）

#### 场景 A：新工单分诊、证据核验与安全人工审批
用户输入一条工单（或从本地同步的工单中挑选一条；以下编号、回复和分数均为界面示意，并非已核实的真实案例）：
> **标题**：`Depends` nested dependency caches wrong value across calls  
> **内容**：我在 FastAPI 路由里套了两层 `Depends`，发现子依赖被重复缓存了，请问怎么在单次请求里关闭缓存？版本 0.115。

点击**「开始处理」**后，后端异步执行分诊流程并通过 SSE 实时推送状态快照与节点事件：
1. **前置查重（`detect_duplicates`）**：在指定知识快照或 `live`（实时在线视图/真实执行模式） 视图的 `kb_index`（知识库检索索引集合） 中执行混合查重（语义 + 词法），返回 Top-5 相似历史工单（如 `#8123`，相似度 `0.89`）。
2. **两维正交分拣（`classify_ticket`）**：结合 Top-5 相似历史单，输出严格 **4 分类** `category`（工单4分类枚举，此处为 `usage_question` 使用咨询）+ 独立重复判定（`is_duplicate` 是否重复 与 `duplicate_of_number` 重复指向的原工单编号）+ 优先级（`P2`）+ 模块（`dependencies`）+ 信息是否完整（`needs_clarification` 是否信息不足需追问）。
3. **双语混合检索与结构化草稿生成（`hybrid_retrieve` -> `draft_grounded_reply`）**：同时结合英文/代码标识符词法、中文三元组词法与多语言语义向量检索 Top-6 证据，模型返回结构化结论与对应证据 ID/片段，再由程序统一渲染回复文本与引用标识（如 `[Doc: docs/zh/docs/tutorial/dependencies/sub-dependencies.md#使用相同的依赖]`、`[Issue #8123]`）。
4. **两层核验防捏造（`verify_citations` + `verify_faithfulness`）**：
   - 第一层纯代码核验：校验结构完整性、是否缺失引用（空引用）、格式是否合法、每个引用 ID 是否属于本次检索白名单；
   - 第二层证据忠实度复核：核查每条结论是否确实受对应引用片段支持（防止“引用真实文档但写出相反建议”）。
   - 任一层失败且重试次数 `< 2`，打回定向重写；若仍失败或证据不足/置信度低于阈值，进入**转人工（`escalated`，已转人工接管状态）**，禁止放行原 AI 草稿。
5. **持久化断点审批（`human_approval_gate`）**：状态落盘至 PostgreSQL Checkpointer 与业务表并暂停，页面弹出绑定具体草稿版本号的审批卡片：

```text
┌──────────────────────────────────────────────────────────────────────┐
│ [待人工审批] 工单 #9901（状态：waiting_approval | 草稿版本：v1）       │
├──────────────────────────────────────────────────────────────────────┤
│ 问题分类：usage_question  |  是否重复：否  |  优先级：P2              │
│ 归属模块：dependencies    |  置信度：0.88 (模型自评，非校准概率)        │
│ 相似历史单：#8123 (0.89), #6412 (0.71)                               │
├──────────────────────────────────────────────────────────────────────┤
│ 建议回复草稿（引用来源已核验，忠实度复核通过 ✅）：                    │
│ 你可以在嵌套声明子依赖时显式传入 `use_cache=False`，                  │
│ 这样同一次请求内每次调用都会重新执行依赖函数。                         │
│ 参考依据：[Doc: docs/zh/docs/tutorial/dependencies/sub-dependencies] │
│ 相关历史问题：[Issue #8123]                                           │
├──────────────────────────────────────────────────────────────────────┤
│ 待执行外部动作（当前模式：Dry-Run | 均来自受信目标白名单）：           │
│ 1. 为工单打标签：["question", "dependencies"]                         │
│ 2. 发布回复草稿（绑定草稿哈希 sha256:9f2c...）                         │
│ 3. 推送摘要卡片到飞书测试群（目标 ID：feishu_test_group）              │
│                                                                      │
│   [ ✅ 同意执行 ]    [ ✏️ 编辑草稿并重新核验 ]    [ ❌ 驳回终止 ]      │
└──────────────────────────────────────────────────────────────────────┘
```

点击「同意执行」后，后端通过数据库行锁与版本比较只接受一次审批，并为每个外部动作生成幂等键落账后再执行。即便中间刷新网页、网络重试或重启后端，也能安全恢复且不会未经核对重复发送。

#### 场景 B：信息缺失追问与低置信度转人工（严格隔离失败草稿）
- **情况 1（信息极度缺失 `needs_clarification = true`）**：跳过知识检索，生成礼貌的追问草稿（明确归类为 `reply_mode = 'clarification'`，允许无知识库引用，但禁止包含未经核验的技术修复结论），仍需人工审批确认后发出。
- **情况 2（证据不足、忠实度不通过、重写 2 次仍失败或置信度 `< 0.6`）**：状态直接流转至 **`escalated`（已转人工接管状态）**，界面标红展示失败原因与检索线索。**原失败 AI 草稿永久禁止直接点击“同意发送”**；人工仅可执行三种操作：`确认转人工交接（仅发内部交接通知）`、`基于线索人工重写新草稿（生成新版本并重验）` 或 `驳回关闭`。

#### 场景 C：中英双语知识库检索对比页
支持输入纯英文（`how to disable dependency cache`）、纯中文（`FastAPI 子依赖怎么关闭缓存`）以及中英混合技术问题（`Depends 子依赖缓存 ValidationError`），并排展示：
- 语义检索（`pgvector`）Top-K 结果；
- 词法检索（英文/代码标识符 `tsvector` + 中文 `pg_trgm`）Top-K 结果；
- RRF 融合重排后的最终 Top-6 结果。  
页面同时展示离线消融评测的实测数据（按纯英文、纯中文、中英混合分拆报告），客观呈现混合检索的优势与适用边界。

#### 场景 D：主管用自然语言做安全只读统计（Text-to-SQL）
内置 5 个典型示例问题，例如：
> “最近 90 天，各模块的 Bug 工单数排名前 5 是哪些？每个模块的平均/中位首次维护者响应时长是多少，未响应工单有多少条？”

系统严格按 4 步执行：
1. **注入受控统计视图与口径**：只向模型暴露 `analytics` Schema 中的统计视图定义及当前样本覆盖口径（时间窗、筛选规则、样本量）；
2. **两道硬安全门**：
   - 应用层 `sqlglot` 全 AST 递归白名单校验（单条只读 `SELECT`、禁止写入/锁定/递归 CTE/非白名单表与函数、强制行数与结果大小上限）；
   - 数据库层专用最小权限角色 `supportgraph_readonly`（PostgreSQL专用最小权限只读数据库角色） 在显式 `READ ONLY` 事务中执行（仅对 `analytics` 视图有 `SELECT` 权限，3 秒 `statement_timeout`（PostgreSQL单条SQL最大执行超时参数），超时必然回滚）；
3. **报错分级处理**：权限/策略违规直接拦截并记审计日志，**不喂回模型**；仅对普通语法/列名错误先做脱敏，再交给反思修复节点重试（最多 2 次）；
4. **透明口径输出**：返回数据表、图表配置、自然语言结论，并在卡片顶部固定展示**统计口径说明**（如时间窗锚点、来源类型 `issue`/`discussion`、未响应 `NULL` 数量与占比）。

#### 场景 E：一键运行可复现离线评测，输出完整成绩单
运行评测脚本对冻结快照下的 `eval_holdout`（留出正式测试集） 工单测试集 + 25 道 SQL 业务分析题 + 安全拦截集自动打分，输出可复查的量化报告（示例格式，所有数值以实测为准）：

| 评测维度 | 口径说明（强制披露分母与前提） | 展示指标示例 |
| :--- | :--- | :--- |
| 工单 4 分类（Macro-F1） | `bug / usage_question / feature_request / other`，对照人工复核标准答案（报告逐类 F1 与样本数） | `Macro-F1 = X.XX (N=...)` |
| 重复工单查重（Recall@5） | 仅在确认重复且原单位于冻结 `kb_index`（知识库检索索引集合） 的样本上计算，同时列出排除样本数 | `Recall@5 = X.XX (N_dup=..., excluded=...)` |
| 引用来源有效性 | 统计有效引用率、空/畸形/捏造引用拦截率与重试修复率（不虚标“零幻觉”） | `有效率 XX% \| 拦截 XX/XX` |
| 证据忠实度 & 答复覆盖率 | 独立评分的 Claim Faithfulness + 转人工率 + AI 有效解答覆盖率（公式见 6.1） | `忠实度 XX% \| 转人工 XX% \| 覆盖率 XX%` |
| 答案要点对齐分（1–5 分） | 对照人工复核的参考答案要点（明确 1–5 分量表 + >=20% 人工盲评一致性） | `X.X / 5.0 (Kappa=X.XX)` |
| Text-to-SQL 执行率 vs 正确率 | 25 道冻结快照题，分开报告可执行率与**结果集语义正确率**（首次 -> 反思后） | `执行 XX%->XX% \| 结果正确 XX%->XX%` |
| 恶意 SQL 拦截测试 | 既定攻击样例拦截结果 + 绕过提示词直接调用执行模块的 AST/权限单测 | `样例 X/X 拦截 + 单测全通过` |
| 全口径延迟与成本 | 含主/备模型、重写、SQL 反思与忠实度校验全部调用的 P50/P95 延迟与总成本 | `P50 X.Xs / P95 X.Xs / ¥0.0XX/单` |

---

### 3. 面向不同面试场景的叙事侧重点
- **国内中小私企**：聚焦「工单智能分诊 + 双语混合检索 + 只读 Text-to-SQL 运营看板 + 飞书通知与人工审批」，突出证据核验、低置信度安全转人工、审批防并发/防重发、模型限流降级。
- **外企**：聚焦「Production-Grade Support Triage Multi-Agent」，突出冻结快照防回流泄漏 Eval 协议、人工复核标准答案、LangGraph 断点审批与幂等动作账本、PostgreSQL 最小权限 + 全 AST 白名单 SQL 护栏、以及与 HTTP 共用内部服务的 MCP 工具层。

---

## 第二部分：范围边界、安全前提与环境约束

### 1. 本次明确做什么（In Scope）
- 真实 GitHub 仓库（默认 `fastapi/fastapi`，支持配置切换）的增量同步与冻结快照脚本（中英文文档 + 历史工单 + 可选 Q&A Discussions + GraphQL 重复事件）；
- 三个高内聚核心内部模块：`knowledge_snapshot`（数据快照与检索）、`triage_workflow`（分诊、审批与执行）、`readonly_analytics`（只读统计分析）；
- 两条 LangGraph 流水线：`triage_graph`（工单分诊与人工审批LangGraph主流程图） 与 `analytics_graph`（只读Text-to-SQL数据分析LangGraph子流程图）；
- 后端可靠性基础件：主备模型切换（Fallback）+ 成本熔断、Redis 限流与版本化 Embedding 缓存、受控后台任务执行器与支持 `state_snapshot`（SSE连接首帧推送的完整状态快照事件） / `Last-Event-ID`（SSE断线重连时携带的最后已收事件序号请求头） 的 SSE 流、结构化日志与可选 Langfuse 追踪；
- 5 个轻量 MCP 工具（宿主机 `stdio` 客户端复用 FastAPI 受信接口）；
- 极简中英双语单页控制台（FastAPI 托管，单端口访问）；
- 自动化单测（Mock LLM 分支测试 + 真实 Postgres 并发审批/恢复/SQL 越权测试）+ 离线评测套件 + Docker Compose + GitHub Actions CI + 全英文 README。

### 2. 本次明确不做什么（Out of Scope）
- 不做商业收费、注册登录或多租户 RBAC 权限体系；
- 默认**绝不**向 FastAPI 等第三方公开仓库真实发评论或改标签（默认 `dry_run`（安全演练模式，不发真实外部请求）；真实写动作仅限在服务端环境变量白名单中显式配置的自有测试仓库或飞书测试群 Webhook）；
- 不引入本地重型 GPU 模型或独立的 Elasticsearch / Milvus（收口于 PostgreSQL 16 + Redis 7）。

### 3. 本地信任边界与输入安全前提
本系统定位为**单机本地开发与演示环境**，明确声明以下安全前提：
1. **网络边界**：Docker Compose 的宿主机映射端口显式绑定 `127.0.0.1`；容器内仅在项目专用网络互通（容器进程按需监听其网络接口），不向局域网发布端口。配置严格 Allowed Hosts 与精确同源 CORS 白名单，不承诺直接暴露至局域网或公网。
2. **统一受信入口**：所有 `/api/*`（含查询、同步、SSE、审批、核对）强制校验 `X-SupportGraph-Local-Token`（本地API访问鉴权请求头密钥），密钥从本机环境读取，不写入仓库、URL 或日志。浏览器用户在本机页面配置密钥，MCP 从环境读取；不提供跨源可读的密钥下发入口。写请求只接受 `application/json`；浏览器 `Origin` 必须为配置的精确同源地址，拒绝 `null`/不匹配来源；无 `Origin` 的 stdio 客户端仍须校验密钥。CORS、Host 校验与令牌均为必选。页面以转义文本或禁用原始 HTML 的 Markdown 渲染工单/模型输出，禁止脚本、事件属性及 `javascript:` 链接。
3. **不可信内容隔离（防 Prompt Injection）**：所有来自 GitHub 的工单正文、评论和文档内容均作为**不可信数据（Untrusted Data）**处理。模型无权从工单正文或检索文档中获取修改执行目标仓库、Webhook 地址、SQL 权限或绕过审批的指令；所有外部目标均强制从服务端静态白名单解析。

### 4. 成本目标与 D 盘存储约束
- **固定月租 ¥0**：本地 Docker Compose 运行 PostgreSQL 16（含 `pgvector` 与 `pg_trgm`）+ Redis 7 + FastAPI。
- **API 预算目标（非未经测量的硬承诺）**：项目目标将调试与单轮评测 API 费用控制在 **¥5–¥15**、总体研发周期控制在 **3 周左右**。在正式全量同步与评测前，须在 **Phase 0 小样本试采**阶段记录真实文档切块数、Embedding 费用、主备模型与重试/校验开销，按实测外推并配置硬预算上限（`MAX_DAILY_BUDGET_CNY`（每日大模型API费用硬熔断上限环境变量） / 单任务最大调用轮数）防止费用失控。
- **D 盘存储落地要求**：代码仓库、数据挂载目录（Bind Mount）、评测产物和模型缓存配置位于 `D:\Workspace\Project 1`。需要特别说明的是，Windows 下 Docker Desktop（WSL2 后端）默认将镜像与虚拟磁盘存放在 `C:` 盘用户目录，仅将项目代码放在 D 盘**不能保证**不占 C 盘。因此环境初始化阶段必须显式执行并验证：
  1. 在 Docker Desktop 设置（或 `wsl --export/--import`）中将 WSL2 数据目录与镜像存储迁移至 `D:` 盘；
  2. 将 Docker Compose 的 Postgres/Redis 持久化卷改为 `D:\Workspace\Project 1\data\...` 挂载路径；
  3. 将 Python/uv/pip 缓存环境变量指向 `D:` 盘并逐项验证实际占用路径。

---

## 第三部分：工程架构、数据合同与流水线规格

### 0. 模块划分与核心接口不变量
为避免过度分层，后端收敛为 **3 个核心领域模块**，HTTP API 与 MCP Server 均通过同一套内部 Service 接口调用：

| 核心模块 | 职责范围 | 必须维护的核心不变量（Invariant） |
| :--- | :--- | :--- |
| `knowledge_snapshot` | GitHub 增量同步、快照冻结、分块向量化、双语混合检索与查重 | 只返回指定不可变知识版本的内容及来源；无法证明满足截止规则的内容不得入评测索引。在线 `live`（实时在线视图/真实执行模式） 在任务创建时解析为一个固定 `knowledge_context_id`（固定知识库版本上下文ID），同一任务中途不切换版本 |
| `triage_workflow` | `triage_graph`（工单分诊与人工审批LangGraph主流程图） 执行、草稿两层核验、审批状态机、并发锁、动作幂等账本与 SSE 任务调度 | 任何外部动作都必须绑定已确认的草稿版本与受信目标白名单；单次审批只生效一次；异常超时不盲目重发 |
| `readonly_analytics` | `analytics` 统计视图管理、`sqlglot` AST 白名单校验、只读执行、脱敏反思与口径注入 | 即使绕过提示词直接输入恶意 SQL，也绝无法读取非白名单数据、调用高危函数或执行写操作，且必输出真实统计口径 |

**Interface 与依赖方向**：`knowledge_snapshot.search(context_id, query, kind, top_k)` 返回带版本、稳定来源 ID 与内容哈希的证据；`triage_workflow.start/get/prepare_review/decide/reconcile` 对外隐藏图、审批锁和动作账本；`readonly_analytics.query(question, analytics_snapshot_id)` 对外隐藏 SQL 生成与执行权限。HTTP/MCP 仅做输入校验与协议转换，不直接写业务表或恢复图；分诊可依赖知识接口，分析读取已发布统计快照，两者不读写对方运行表。评测运行器经同一 Interface 调用，只让独立评分进程读取 Ground Truth。先实现内存测试 Adapter 与 PostgreSQL/远端 Adapter 的真实差异，不为尚未使用的供应商增加空壳层。

---

### 1. 数据同步合同、分类/重复规范与防泄题冻结协议

#### 1.1 增量同步合同（GitHub REST + GraphQL）
同步器按仓库配置文件（`config/repos/<repo>.yaml`，定义文档路径、语言目录、标签规则、模块词典与统计窗口）增量拉取数据：
1. **官方文档同步（`doc_chunks` 官方文档Markdown切片表）**：
   - 记录拉取时的精确 Git Commit SHA（`doc_commit_sha` 文档对应的Git提交哈希）与文件 Blob SHA；
   - 按 Markdown 标题层级切块，保留 `file_path`（文档仓库相对路径）、`heading`（Markdown章节标题）、`chunk_index`（文档切片序号）、`chunk_hash`（文档切片内容哈希），记录 `embedding_model`（向量化模型名称） 与 `embedding_dim`（向量维度大小）（更换模型时不会复用旧向量）。
2. **工单与问答同步（`issues`（最新工单与问答源数据表） + `issue_comments`（最新工单评论表））**：
   - **REST 排除 PR**：调用 GitHub REST `/issues` 接口时，必须显式跳过包含 `pull_request`（GitHub接口中标识PR的字段） 字段的记录，防止将 PR 混入 Issue。
    - **幂等与断点续传**：以 `(repo, source_type, source_node_id)` 为联合唯一键，分页数据与页游标同事务提交；REST 显式 `state=all`，本地按创建时间过滤目标窗口（`since`（GitHub接口按更新时间过滤的起始参数） 是更新时间过滤，不能代替创建窗口）。增量以 updated 高水位及重叠窗口重拉后按 ID/版本去重；评论与 Timeline 分别分页，不因主帖未变而漏掉评论更新。遇到限流/失败保留游标退避重跑，未完整采集不得标 complete。删除/不可访问记录保留 tombstone 与排除原因，不破坏冻结版本。
   - **统计口径与知识库语料解耦**：
     - 针对**运营统计时间窗**（如最近 90 天，`stats_window_start ~ synced_at`），拉取该窗口内**全量目标 Issue**（含 `open`/`closed`、已回复与未回复），避免只采“已关闭且有回复”造成运营指标严重幸存者偏差；
     - 针对**历史知识库与评测语料**，拉取指定历史窗口的已关闭工单及可选 Answered Q&A Discussions（`source_type = 'discussion'`），通过布尔标记（如 `has_maintainer_reply`（是否存在官方维护者回复）、`is_closed`（工单是否已关闭））区分是否可用于知识问答，而非直接丢弃未关闭/未回复工单。
   - **维护者回复两维分离**：
      - 运营统计使用可审计的维护者代理规则：`author_association IN ('OWNER', 'MEMBER', 'COLLABORATOR')`，排除机器人类型、`[bot]` 用户、配置黑名单及工单作者本人的回复；记录 `maintainer_rule_version`（维护者判定规则版本号） 与观测时的 association。该规则不声称精确还原历史任职身份；评测证据作者另经人工复核；
     - 分别记录 **首次维护者回复**（`first_maintainer_reply_id`（首次维护者回复评论ID）, `first_maintainer_reply_at`（首次维护者回复时间）, `first_response_seconds`（首次维护者响应耗时秒数）；未回复则严格保持 `NULL`，绝不填 `0`）与 **解决性回复**（`resolution_reply_id`（解决性回复评论ID）, `resolution_reply_at`（解决性回复时间）, `resolution_reply_body`（解决性回复正文），规则初筛排除仅追问复现信息或模板关单的评论，评测集须人工复核确认）。
   - **增量同步不破坏既有划分**：一旦记录被某个冻结评测快照绑定，后续日常增量同步更新只写入最新版本字段/最新 `live`（实时在线视图/真实执行模式） 视图，**严禁覆写既有冻结快照的 `dataset_split`（数据集划分：知识库/测试/在线） 或冻结时刻的知识文本**。

#### 1.2 全局统一分类体系（4 分类 + 独立重复维度）
全系统统一采用**两维正交建模**，彻底消除原文档“4 分类 vs 5 类别”的自相矛盾：
1. **问题类型 `category`（工单严格 4 分类枚举：缺陷/咨询/需求/其他）**：
   - `bug`：程序缺陷、异常行为或回归问题；
   - `usage_question`：使用方式、配置、API 理解与最佳实践咨询；
   - `feature_request`：新特性建议、增强需求或架构改进提案；
   - `other`：不属于前三类的杂项（如文档纠错、社区事务、信息不足且无法归类等）。
   - *全链路一致性*：此 4 值枚举作为唯一标准贯穿 PostgreSQL `CHECK` 约束、Pydantic/LLM 结构化输出 Schema、前端展示、`analytics` 统计视图与评测评分器。
2. **重复关系独立维度**：
    - `is_duplicate`（是否判定为重复工单）（`bool`）与 `duplicate_of_node_id`（重复指向的原工单全局节点ID）（`text | null`，身份主键）、`duplicate_of_repo`（重复指向的原工单所属仓库）（`text | null`）、`duplicate_of_number`（重复指向的原工单展示编号）（`int | null`，仅展示）。此命名贯穿源数据、模型输出、运行表与前端；评分字段对应 `gold_duplicate_of_node_id`（人工复核的重复原工单节点ID）。`is_duplicate=false` 时目标字段必须全为 `NULL`；模型判真时目标必须为本次查重候选中的同仓库 Issue，禁止只按编号认定身份。
   - 一条工单可以同时具备 `category = 'bug'` 且 `is_duplicate = true, duplicate_of_number = 8123`，完整保留业务语义。
3. **规则初始化标注 vs 人工复核标准答案**：
   - **初始规则标注（`auto_category`（规则自动初始化的4分类）, `auto_module_tag`（规则自动匹配的模块标签）, `auto_priority`（规则自动初始化的优先级））**：入库时按仓库配置规则确定性生成，仅用于冷启动运营统计与检索辅助，**绝不直接作为评测 Ground Truth**。规则优先级为 `bug > feature_request > usage_question > other`；若单条工单同时命中多个冲突标签（如既有 `bug` 缺陷标签又有 `question` 咨询标签），记录 `label_conflict = true` 供后续复核。`module_tag`（工单归属的功能模块标签） 按仓库配置词典匹配标题/标签/正文，未命中归 `general`；`priority`（工单紧急优先级：`P0`–`P3`）依据崩溃/安全/阻塞关键词及标签规则初始化。
   - **人工复核标准答案（`eval_ground_truth`（人工复核的标准答案表，仅评分器可读） 表）**：进入 `eval_dev`（开发调参评测集） 与 `eval_holdout`（留出正式测试集） 的每一条样本，必须经人工按标注指南核验并落库：`gold_category`（人工复核的标准4分类答案）、`gold_is_duplicate`（人工复核的是否重复标准答案）、`gold_duplicate_of_node_id`（人工复核的重复原工单节点ID）、`gold_answer_points`（人工复核的参考答案核心要点列表）、`gold_evidence_refs`（人工复核的标准证据引用ID列表）、`answerability`（基于冻结知识库的可回答性标注）（`answerable`（当前知识库可回答） / `needs_clarification`（是否因信息不足需先追问） / `out_of_scope`（超出知识库覆盖范围））、`annotation_version`（人工标注版本号） 与 `adjudication_note`（争议样本的人工裁决说明；无法裁决或原文缺失样本移入排除清单并记录原因）。

#### 1.3 重复工单关系判定规则（按 GitHub 官方语义）
1. **一级强证据**：分页读取完整 Timeline，保存 `MarkedAsDuplicateEvent` / `UnmarkedAsDuplicateEvent` 的事件 ID、`createdAt`（GitHub GraphQL事件创建时间）、原始返回次序、`canonical.id/repository.nameWithOwner/number/__typename`。以 `(createdAt, timeline_ordinal)` 排序，按目标 ID 回放，撤销只撤销对应关系；撤销后再次标记应恢复为已标记。分页未完成、事件缺失或 `canonical=null` 时标为 `unresolved`，不得猜测原单。知识快照只回放 `createdAt < eval_cutoff_at` 的事件；评分关系另冻结 `relation_as_of`（重复关系评分冻结截止时间），可使用问题解决后的关系，但绝不提供给推理图。
2. **辅助声明**：维护者非机器人评论中的明确重复声明（如 `Duplicate of #123`）只能生成待复核关系，记录作者、评论 ID、版本、时间、`parser_rule`（评论文本解析重复声明的规则名）。评测需人工确认；官方撤销不得被更早的评论重新覆盖。互相冲突的原单、环或不可裁决链移入排除清单，不能随意选一个。
3. **普通引用**：`cross-referenced` 仅存 `candidate_refs`（普通交叉引用候选列表），不能据此判重复。`duplicate_relation_status`（重复关系确认状态枚举） 固定为 `none / candidate / confirmed / unmarked / cross_repo / pr_target / unresolved`；与 `is_duplicate`（是否判定为重复工单） 的映射由人工/已确认事件产生，不把缺资料当“确认非重复”。
4. **身份与计分**：本轮只评同仓库 Issue 的**直接确认原单**，不自动追溯到重复链的根。`gold_duplicate_of_node_id`（人工复核的重复原工单节点ID） 唯一标识原单；跨仓库、PR 目标、撤销、缺资料及原单不在快照等分别披露排除原因。`canonical_in_kb`（重复指向的原工单是否在当前知识快照中） 从该评测快照成员集合推导，不能读取 live 标记。查重 Top-5 必须先按 Issue Node ID 去重，不混入文档切片、不包含输入工单自身；单原单情形的 Recall@5 = 命中原单的合格样本数 / 合格重复样本数（等价 Hit@5）。合格集合为已人工确认、同仓库 Issue、`gold_is_duplicate=true AND canonical_in_kb=true`；分母为 0 时报告 N/A。多原因排除按固定优先级 `unresolved -> unmarked -> cross_repo -> pr_target -> canonical_not_in_kb` 计一次，并保留全部原因明细。

#### 1.4 防泄题冻结快照协议（Point-in-Time Frozen Snapshot）
本系统采用 **“可验证的截止前知识子集”** 协议：宁可排除无法重建的材料，也不能把当前版本冒充历史版本。所有时间统一 UTC，知识可用时间严格 `< eval_cutoff_at`，测试问题 `created_at >= eval_cutoff_at`；相等时不入知识库。
1. **内容级历史版本证明**：
    - 文档固定 `doc_commit_sha`（文档对应的Git提交哈希）、Blob SHA、路径与内容哈希，并记录该版本在截止前已存在于目标仓库的可复查来源（例如截止前存档/采集记录）。提交日期本身不足以证明公开可用时间。无法证明则排除或重新选择 cutoff，不能静默选当前 HEAD。
    - Issue 标题/正文、每条评论、Discussion 主帖/回答分别记录 `source_created_at`（源对象创建时间）、`source_updated_at`（源对象最后更新时间）、`observed_at`（本地同步观测采集时间）、`content_sha256`（正文内容SHA-256哈希） 与 `version_provenance`（历史版本来源证明信息）。评论即使创建早于 cutoff，只要在 cutoff 后被编辑，也不能使用其当前正文。存在截止前存档则使用存档；否则只纳入 `created_at < cutoff AND updated_at < cutoff` 的当前文本。时间缺失、歧义或不能证明未改写时排除。Issue `updated_at`（记录最后更新时间） 可能由非正文事件更新；没有独立正文版本证明时也保守排除，不能以“没看到编辑痕迹”为放行条件。
    - 若要以“已解决历史单”进入索引，关闭事件与解决性回复也须可证明在 cutoff 前；无法还原的标签、重复关系、解决状态和摘要不进入模型上下文。绝不从 `issues.latest_embedding`、当前 `resolution_reply_body`（解决性回复正文） 或当前标签派生冻结文本；冻结文本确定后重新生成向量与词法索引。
2. **冻结题面与标准答案**：
    - 新表 `eval_inputs`（冻结评测题面表，不含答案） 只存 `title/body/created_at/author/source_node_id` 与原始问题版本证明。题面使用首次提问版本；后续编辑可能包含答案，拿不到原始版本且不能人工证明编辑不含解决信息时排除。评分进程独立读取 `eval_ground_truth`（人工复核的标准答案表，仅评分器可读），`answerability`（基于冻结知识库的可回答性标注） 必须相对于本次冻结 KB 判定；未来维护者回复可帮助标注，但不能把仅未来知识可回答的问题标为当前可回答。
    - 目标规模先试采再冻结：`eval_dev`（开发调参评测集） 约 20–30 条，`eval_holdout`（留出正式测试集） 约 100 条。不足如实披露。按 4 类、语言、可回答性及重复维度记录数量；同一题面/近重复题面不能分散到 dev 与 holdout，历史原单仍可按协议留在 KB。调参、检索消融与阈值选择只用 dev；看过 holdout 成绩后若再调参，必须换新 holdout 版本，并披露此前使用。
3. **不可变清单与存储约束**：
    - Manifest 固定 snapshot/cutoff、文档版本证明、KB 每项内容哈希与来源版本、dev/holdout ID 及题面哈希、排除原因、标注版本/哈希、切块/检索/Embedding 配置版本和随机种子。文件采用约定规范 JSON（UTF-8、键排序、无多余空白）计算 `manifest_sha256`（快照清单SHA-256校验哈希），校验和字段不参与自身哈希。
    - `eval_snapshots`（冻结评测快照元数据表） 状态为 `building/frozen`；构建事务校验引用与全部哈希后才发布 `frozen`（已冻结不可变）。数据库触发器阻止已冻结快照的 UPDATE/DELETE 及其 KB、题面、评分子记录的 INSERT/UPDATE/DELETE；构建写入与冻结均锁父快照行，避免检查后并发追加。日常同步角色无写权限；修改标注或内容必须创建新 snapshot。运行前验证文件、数据库成员与内容哈希一致，不能只验证 ID 清单。
    - `kb_snapshot_items`（冻结知识快照条目与向量表） 只含允许检索的历史单与文档；dev/holdout 不入此表。评测推理角色只能读指定快照的 KB 与 `eval_inputs`（冻结评测题面表，不含答案），不能读 `issues/issue_comments/eval_ground_truth`；三路召回、查重、重写、引用核验和任何缓存全部绑定同一快照，禁止失败时回退 live 或外网搜索。缓存键包含 snapshot、配置版本和文本哈希。
4. **声明范围**：这是经证明材料的保守子集，不声称完整还原当时全部互联网知识。报告列出无法重建导致的排除数；基础模型预训练可能见过公开工单。模型知识截止未知时写 `unknown`，不得虚构日期。快照不变保证输入不漂移，并不保证远端模型输出每次完全相同。

---

### 2. 核心数据表与只读统计视图

放弃硬性限定“共 6 张表”，按领域职责与不可变契约设计清晰表结构：

| 表 / 视图名 | 所属 Schema | 职责与核心字段 |
| :--- | :--- | :--- |
| `issues`（最新工单与问答源数据表） | `public` | 最新源数据：`id`（本地数据库主键ID）, `repo`（目标GitHub仓库名）, `source_type`（来源类型：issue工单或discussion问答） (`issue/discussion`), `source_node_id`（GitHub全局节点唯一ID）（联合唯一）, `issue_number`（GitHub工单展示编号）, `title`（工单标题）, `body`（工单正文内容）, `source_state`（源平台原始状态）, `state`（工单开关状态：open/closed）（Issue 为 open/closed；Discussion 可 NULL）, `is_answered`（Discussion是否已被采纳回答）, `labels`（GitHub原始标签列表）, `auto_category`（规则自动初始化的4分类）, `label_conflict`（是否命中多个互斥标签冲突标记）, `auto_module_tag`（规则自动匹配的模块标签）, `auto_priority`（规则自动初始化的优先级）, `author`（提问或评论作者用户名）, `created_at`（记录或工单创建时间）, `updated_at`（记录最后更新时间）, `closed_at`（工单关闭时间）, `observed_at`（本地同步观测采集时间）, 首次维护者回复 ID/时间/秒数、解决性回复 ID/时间/正文、`is_duplicate`（是否判定为重复工单）, `duplicate_of_node_id`（重复指向的原工单全局节点ID）, `duplicate_of_repo`（重复指向的原工单所属仓库）, `duplicate_of_number`（重复指向的原工单展示编号）, `duplicate_evidence_source`（重复关系证据来源）, `duplicate_relation_status`（重复关系确认状态枚举）, `candidate_refs`（普通交叉引用候选列表）, `latest_embedding`（最新版本的语义向量）, `embedding_model`（向量化模型名称）, `embedding_dim`（向量维度大小）, `tsv_en`（英文全文检索tsvector列）。cutoff 排除状态属于快照成员审计，不设可覆盖所有快照的单一 edited_after_cutoff 字段 |
| `issue_comments`（最新工单评论表） | `public` | 最新评论：`id`（本地数据库主键ID）, `issue_id`（本地工单表外键ID）, `comment_node_id`（GitHub评论全局节点ID）(唯一), `author`（提问或评论作者用户名）, `author_association`（作者与仓库的官方角色关系）, `is_bot`（作者是否为机器人账号）, `body`（工单正文内容）, `created_at`（记录或工单创建时间）, `updated_at`（记录最后更新时间）, `observed_at`（本地同步观测采集时间）, `content_sha256`（正文内容SHA-256哈希）。历史可证明版本由 `source_versions`（历史内容版本证明表） 保存，不能用此表当前正文替代历史正文 |
| `source_versions`（历史内容版本证明表） / `duplicate_events`（GitHub重复标记与撤销事件表） | `public` | 分别保存源内容版本证明（含对象类型、Node ID、版本时间、正文哈希、存档引用）及完整重复事件（事件 ID、目标 Node ID、时间、timeline 次序、采集是否完整）；已绑定 frozen snapshot 的记录不可覆盖 |
| `doc_chunks`（官方文档Markdown切片表） | `public` | 官方文档切片（按 commit 版本保留，不覆盖已冻结快照）：`id`（本地数据库主键ID）, `repo`（目标GitHub仓库名）, `doc_commit_sha`（文档对应的Git提交哈希）, `lang`（文档或查询语言标识：en或zh） (`en`/`zh`), `file_path`（文档仓库相对路径）, `heading`（Markdown章节标题）, `chunk_index`（文档切片序号）, `chunk_hash`（文档切片内容哈希）, `content`（文档切片正文）, `embedding`（文本语义向量）(vector), `embedding_model`（向量化模型名称）, `embedding_dim`（向量维度大小）, `tsv_en`（英文全文检索tsvector列）(tsvector) |
| `sync_state`（同步游标与水位状态表） | `public` | 按 `(repo, source_type, sync_kind)`（仓库名、来源类型、同步任务类型） 联合主键保存已提交分页游标、高水位、观察窗口、覆盖状态、规则版本与发布的 live revision；失败页不推进游标。完整扫描验证后才标 `complete`（同步采集完整），受 `max_issues`（单次同步拉取的最大工单数量上限参数） 截断一律 `partial`（受限截断的部分同步） |
| `knowledge_revisions`（全量知识库上下文版本注册表） / `eval_snapshots`（冻结评测快照元数据表） | `public` | 前者为所有 KB 上下文注册表：`context_id`（知识版本上下文唯一ID）(PK，命名空间 eval:/live:), `kind`（版本/预览类别标识） (`eval/live`), `status`（当前任务或动作所处状态） (`building/frozen`), `content_manifest_sha256`（知识内容清单SHA-256哈希）、配置版本及发布时间；在线与评测内容均不可变。后者 `snapshot_id`（知识/评测快照ID）(PK/FK context_id), `repo`（目标GitHub仓库名）, `status`（当前任务或动作所处状态） (`building/frozen`), `eval_cutoff_at`（评测防泄题冻结截止时间）, `doc_commit_sha`（文档对应的Git提交哈希）, `manifest_sha256`（快照清单SHA-256校验哈希）, `retrieval_config`（检索切块与权重配置快照）, `embedding_revision`（向量化模型与配置版本号）, `annotation_version`（人工标注版本号）, `kb_count`（知识库条目总数）, `dev_count`（开发评测集样本数）, `holdout_count`（留出测试集样本数）, `excluded_summary`（排除样本原因汇总）, `created_at`（记录或工单创建时间） |
| `kb_snapshot_items`（冻结知识快照条目与向量表） | `public` | 冻结 KB 条目：`snapshot_id`（知识/评测快照ID）, `evidence_id`（知识证据唯一标识ID）, `item_type`（知识条目类型：文档或工单） (`doc`/`issue`), `source_node_id`（GitHub全局节点唯一ID）, `source_version_id`（源内容版本记录ID）, `chunk_index`（文档切片序号）, `content_sha256`（正文内容SHA-256哈希）, `frozen_content`（冻结时刻的不可变正文）, `embedding`（文本语义向量）(vector), `embedding_revision`（向量化模型与配置版本号）, `embedding_dim`（向量维度大小）, `tsv_en`（英文全文检索tsvector列）；PK `(snapshot_id,evidence_id)`；`evidence_id`（知识证据唯一标识ID） 可映射快照+源版本+切片哈希。向量按模型版本/维度独立索引，禁止异维度混查 |
| `eval_inputs`（冻结评测题面表，不含答案） | `public` | 冻结题面：PK `(snapshot_id,issue_id)`，唯一 `(snapshot_id,source_node_id)`；`split`（评测子集划分：dev或holdout）, `source_node_id`（GitHub全局节点唯一ID）, `title`（工单标题）, `body`（工单正文内容）, `created_at`（记录或工单创建时间）, `author`（提问或评论作者用户名）, `input_sha256`（评测题面内容SHA-256哈希）, `version_provenance`（历史版本来源证明信息）。与 GT 一一对应，但推理进程没有 GT 权限 |
| `eval_ground_truth`（人工复核的标准答案表，仅评分器可读） | `public` | PK `(snapshot_id,issue_id)`，FK 同版本 eval_inputs；`split`（评测子集划分：dev或holdout）, `gold_category`（人工复核的标准4分类答案）, `gold_is_duplicate`（人工复核的是否重复标准答案）, `gold_duplicate_of_node_id`（人工复核的重复原工单节点ID）, `canonical_in_kb`（重复指向的原工单是否在当前知识快照中）, `relation_as_of`（重复关系评分冻结截止时间）, `gold_answer_points`（人工复核的参考答案核心要点列表）, `gold_evidence_refs`（人工复核的标准证据引用ID列表）（answerable 时必须解析为同一 KB 快照的有效证据）, `annotation_sources`（标注参考原始资料，仅评分器可读）（可含未来解决回复，只给 scorer）, `answerability`（基于冻结知识库的可回答性标注） (`answerable/needs_clarification/out_of_scope`), `annotation_version`（人工标注版本号）, `reviewer`（人工复核标注人）, `reviewed_at`（人工复核完成时间）, `adjudication_note`（争议样本的人工裁决说明） |
| `triage_runs`（分诊运行主状态表，唯一真相源） | `public` | `thread_id`（单次分诊任务的全局线程唯一ID）(PK), `triage_request_id`（发起分诊请求的客户端幂等唯一号）(唯一), `request_sha256`（请求体规范化后的SHA-256哈希）, `issue_id`（本地工单表外键ID）, `run_kind`（运行模式：在线交互或离线评测） (`interactive/evaluation`), `knowledge_context_id`（固定知识库版本上下文ID）(不可空，指向固定 revision/snapshot), `status`（当前任务或动作所处状态） (`running/waiting_approval/escalated/approved/executing/completed/needs_reconciliation/rejected/handed_off/failed`), `state_version`（业务状态乐观锁版本号）, `gate_id`（当前人工审批闸门唯一ID）, `next_gate_id`（人工重写后预留的下一审批闸门ID）, `interrupt_id`（LangGraph断点暂停生成的内部中断ID）, `gate_ready`（审批断点是否已安全落盘且可操作）, `category`（工单4分类枚举：缺陷/咨询/需求/其他）, `is_duplicate`（是否判定为重复工单）, `duplicate_of_node_id/repo/number`, `priority`（工单紧急优先级：P0至P3）, `module_tag`（工单归属的功能模块标签）, `reply_mode`（回复模式：有据解答/追问/证据不足） (`grounded_answer/clarification/insufficient_evidence`), `confidence_score/source`, `draft_version`（草稿不可变递增版本号）, `draft_author_type`（草稿作者类型：AI生成或人工编辑）, `draft_reply`（渲染后的完整回复正文）, `draft_sha256`（回复正文SHA-256校验哈希）, `structured_claims`（结构化技术结论与对应证据列表）, `citations`（草稿引用的来源证据清单）, `verification_status`（两层核验状态结果） (`pending/verified/failed/verified_after_edit/human_overridden`), `draft_sendable`（当前草稿是否允许直接对外发送）, `override_reason`（人工覆盖核验的必填原因说明）, `retry_count`（已触发的自动重写或SQL修复次数）, `action_payload`（待执行外部动作的规范JSON计划）, `action_payload_sha256`（外部动作计划的SHA-256摘要）, `approval_kind`（审批计划类型：对外回复或内部交接） (`reply/handoff`), `approved_draft_version`（审批锁定的最终草稿版本号）, `approved_action_payload_sha256`（审批锁定的最终动作计划哈希）, `execution_mode`（执行模式：演练dry_run或真实live） (`dry_run/live`，创建后不变), `worker_instance_id`（当前领取任务的执行器实例ID）, `lease_expires_at`（执行器任务租约过期时间）, `run_deadline_at`（任务单阶段总运行超时截止时间）, `last_event_seq`（当前线程已提交的最新SSE事件序号）, 模型/调用成本/延迟字段及时间戳 |
| `triage_draft_versions`（不可变草稿版本审计表） | `public` | PK `(thread_id,draft_version)`；不可变 `author_type`（草稿作者类型：AI或人工）, `approval_kind`（审批计划类型：对外回复或内部交接）, `execution_mode`（执行模式：演练dry_run或真实live）, `draft_reply`（渲染后的完整回复正文）, `draft_sha256`（回复正文SHA-256校验哈希）, `structured_claims`（结构化技术结论与对应证据列表）, `citations`（草稿引用的来源证据清单）, `verification_status`（两层核验状态结果）, `verification_report`（逐条核验详细报告）, `verification_policy_version`（核验策略版本号）, `renderer_version`（正文渲染器版本号）, `human_override`（是否由人工显式承担风险覆盖核验失败）, `override_reason`（人工覆盖核验的必填原因说明）, `action_payload`（待执行外部动作的规范JSON计划）, `action_payload_sha256`（外部动作计划的SHA-256摘要）, `created_at`（记录或工单创建时间）；核验结果完成后才发布版本，后续重验产生新版本而非改旧记录 |
| `triage_review_candidates`（人工编辑/交接预审候选表） | `public` | 人工编辑/交接的只读预览：`candidate_id`（人工编辑/交接预审候选记录ID）(PK), `thread_id`（单次分诊任务的全局线程唯一ID）, `base_state_version`（生成预览时所基于的业务状态版本号）, `base_draft_version`（生成预览时所基于的草稿版本号）, `gate_id`（当前人工审批闸门唯一ID）, `proposed_draft_version`（拟发布的新草稿版本号）, 完整渲染文本/结构化证据/核验结果、动作计划及哈希、`override_required`（本次编辑是否需要人工显式覆盖确认）, `expires_at`（预览候选记录的过期时间）；一经生成不可修改，提交过期或基版本不同的预览返回 409 |
| `triage_approvals`（人工审批幂等决策记录表） | `public` | `approval_request_id`（审批请求的客户端幂等唯一号）(PK), `request_sha256`（请求体规范化后的SHA-256哈希）, `thread_id`（单次分诊任务的全局线程唯一ID）, `gate_id`（当前人工审批闸门唯一ID）, `expected_state_version`（前端期望匹配的当前状态版本号）, `expected_draft_version`（前端期望匹配的当前草稿版本号）, `expected_action_payload_sha256`（前端展示并确认的动作计划哈希）, `candidate_id`（人工编辑/交接预审候选记录ID）, `resulting_draft_version`（本次审批最终生效的草稿版本号）, `decision`（人工审批决定类型） (`approve/edit_and_approve/reject/escalate_handoff/human_redraft`), `channel`（发起审批的渠道：Web或MCP）, `human_override`（是否由人工显式承担风险覆盖核验失败）, `override_reason`（人工覆盖核验的必填原因说明）, `response_snapshot`（幂等保存的首次受理响应快照）, `created_at`（记录或工单创建时间）；同请求号不同内容必须 409 |
| `graph_commands`（持久化图唤醒与账本推进命令表） | `public` | 持久化唤醒账本：`command_id`（持久化图唤醒命令唯一ID）(PK), `command_kind`（唤醒命令类型：恢复审批或推进账本） (`resume_gate/advance_ledger`), `thread_id`（单次分诊任务的全局线程唯一ID）, `gate_id`（当前人工审批闸门唯一ID）, `interrupt_id`（LangGraph断点暂停生成的内部中断ID）, `approval_request_id`（审批请求的客户端幂等唯一号）（可空唯一 FK）或 `reconciliation_request_id`（人工核对请求的幂等唯一号）（可空唯一 FK，二者恰一非空）, `status`（当前任务或动作所处状态） (`pending/processing/applied`), `attempt_count`（命令或外部动作已尝试执行的次数）, `last_error`（最近一次失败的错误信息）, 时间戳；与对应决策事务同提交。resume_gate 唤醒图，advance_ledger 直接调用同一动作执行实现，不把核对请求发给旧审批 interrupt |
| `action_executions`（外部动作幂等执行账本表） / `action_reconciliations`（未知状态动作的人工核对审计表） | `public` | 动作表：`action_id`（单个外部动作账本记录唯一ID）(PK), `thread_id`（单次分诊任务的全局线程唯一ID）, `draft_version`（草稿不可变递增版本号）, `action_ordinal`（外部动作在计划中的串行顺序号）, `execution_mode`（执行模式：演练dry_run或真实live）, `idempotency_key`（防止重复发送外部动作的全局幂等键）(UNIQUE), `action_type`（外部动作类型：打标签/回复/飞书/交接） (`add_labels/post_reply/notify_feishu/handoff_notice`), `target_id`（外部接收目标的白名单配置ID）, `target_fingerprint`（外部目标防篡改指纹）, 不可变 `request_payload`（外部动作实际发送的不可变请求体） 与 `request_payload_hash`（外部动作请求体SHA-256哈希）, `status`（当前任务或动作所处状态） (`pending/in_flight/succeeded/failed_retryable/failed_terminal/uncertain_timeout/cancelled`), `action_version`（单个动作记录的乐观锁版本号）, `attempt_id`（单次外部发送尝试的唯一标识ID）, `attempt_count`（命令或外部动作已尝试执行的次数）, `attempt_deadline_at`（单次外部发送尝试的超时时间）, `remote_receipt_id`（远端平台返回的成功回执ID）, `last_error`（最近一次失败的错误信息）。核对表记录唯一 `reconciliation_request_id`（人工核对请求的幂等唯一号）、请求哈希、动作版本、resolution、证据/说明、响应与时间；动作另设 UNIQUE `(thread_id,draft_version,action_ordinal,execution_mode)` |
| `triage_events`（线程级有序SSE事件审计表） | `public` | PK `(thread_id,event_seq)`；`event_type`（SSE推送事件类型名）, `state_version`（业务状态乐观锁版本号）, `payload`（事件携带的JSON载荷数据）, `created_at`（记录或工单创建时间）。同线程变更持有运行行锁、递增 `last_event_seq`（当前线程已提交的最新SSE事件序号） 并与事件同事务提交，SSE `id`（本地数据库主键ID） 为线程内 `event_seq`，不以可能先分配后提交的全局 BIGSERIAL 作为恢复游标 |
| `analytics_snapshots`（不可变统计快照元数据表） / `analytics_snapshot_issues`（不可变统计快照工单行表） | `public` | 不可变统计数据版本与行集合：metadata 含 `analytics_snapshot_id`（冻结统计分析快照ID）, `status`（当前任务或动作所处状态） (`building/frozen`), `as_of_timestamp`（统计时间窗的统一UTC基准时间点）, `observation_start/end`（同步观测起止时间）, `scope`（统计快照覆盖的数据范围说明）, `coverage_status`（统计数据采集完整性：完整或部分）, `row_count`（SQL查询返回或快照包含的总行数）, `content_sha256`（正文内容SHA-256哈希）, `label_rule_version`（规则自动打标的版本号）；行表 PK `(analytics_snapshot_id,repo,source_type,source_node_id)`，保存下列统计视图的原始列；发布后行集合及元数据禁止 INSERT/UPDATE/DELETE，由锁父快照行的触发器与角色权限保证 |
| `analytics_runs`（只读数据分析执行历史表） | `public` | 只读分析历史表：`id`（本地数据库主键ID）, `question`（用户输入的自然语言统计问题）, `scope_metadata`（绑定返回给前端的统计口径元数据）(JSONB), `generated_sql`（大模型生成并经编译后的只读SQL）, `retry_count`（已触发的自动重写或SQL修复次数）, `error_class`（运行或SQL执行错误分类枚举） (`none/policy_violation/syntax_or_schema/timeout/resource_limit/invalid_snapshot/scope_not_covered/budget_or_model/internal_error`), `execution_ok`（SQL是否成功执行并返回有效结果）(bool), `row_count`（SQL查询返回或快照包含的总行数）, `answer_summary`（基于查询结果生成的自然语言总结）, `model_used`（实际完成调用的模型名称）, `total_tokens`（累计消耗的总Token数）, `total_cost_cny`（累计估算总费用人民币）, `latency_ms`（节点或请求执行耗时毫秒）, `created_at`（记录或工单创建时间） |
| LangGraph Checkpointer 表 | `public` | 由 `langgraph-checkpoint-postgres` 自动维护，仅存图断点，**业务审批状态与动作幂等以 `triage_runs`（分诊运行主状态表，唯一真相源） + `action_executions`（外部动作幂等执行账本表） 为唯一真相源** |
| `v_issues_stats`（工单只读统计视图） | `analytics` | 只读快照投影视图，显式暴露 `repo`（目标GitHub仓库名）, `source_type`（来源类型：issue工单或discussion问答）, `issue_number`（GitHub工单展示编号）, `state`（工单开关状态：open/closed）, `category`（工单4分类枚举：缺陷/咨询/需求/其他） (`auto_category`（规则自动初始化的4分类）), `module_tag`（工单归属的功能模块标签） (`auto_module_tag`（规则自动匹配的模块标签）), `priority`（工单紧急优先级：P0至P3） (`auto_priority`（规则自动初始化的优先级）), `is_duplicate`（是否判定为重复工单）, `created_at`（记录或工单创建时间）, `closed_at`（工单关闭时间）, `first_response_seconds`（首次维护者响应耗时秒数）, `has_maintainer_reply`（是否存在官方维护者回复）；源为固定统计快照行表，不读 live `issues`（最新工单与问答源数据表）。不含正文、向量、内部运行表或系统列 |
| `v_sync_coverage`（同步覆盖口径只读视图） | `analytics` | 统计口径元数据视图：暴露 `repo`（目标GitHub仓库名）, `stats_window_start`（统计观察时间窗起始时间）, `stats_window_end`（统计观察时间窗结束时间）, `last_synced_at`（最近一次成功同步时间）, `stats_scope_desc`（人类可读的统计样本覆盖说明）, `total_synced_records`（统计窗口内已同步总记录数）, `unreplied_count`（尚未获得维护者回复的工单数） |

**键、类型与约束**：ID 类型使用 UUID（本地运行/动作/请求）或 text（GitHub Node、上下文/快照 ID），所有时间为 timestamptz，哈希为固定 64 位十六进制 SHA-256。表内枚举须有 CHECK/Pydantic 共用定义；初始尚未分类字段可 NULL，不得为凑约束捏造 category。KB 表的 `snapshot_id`（知识/评测快照ID） 是历史列名，FK 指向 `knowledge_revisions.context_id`，因此 live 固定版本也可存入；eval_snapshot_id 与该评测 context_id 相同。所有检索 SQL 绑定 `WHERE snapshot_id=:knowledge_context_id`，不能接受工单正文覆盖参数。版本/快照子表设置相应 FK、UNIQUE 与禁止冻结后追加或 UPDATE/DELETE 的约束；删除不级联破坏审计。`state_version`（业务状态乐观锁版本号） 仅在业务状态/草稿/计划变更时递增，心跳与节点日志不使审批预览过期。动作每次状态改变递增 `action_version`（单个动作记录的乐观锁版本号）；批准版本及动作的 `(thread_id,draft_version)` 必须引用版本审计表。`analytics_runs.error_class` 另含 `resource_limit/invalid_snapshot/scope_not_covered/budget_or_model/internal_error`，不强把所有异常归为 SQL 语法问题。

---

### 3. 核心流水线 1：`triage_graph`（工单分诊、核验、状态机与幂等执行主流程图）

#### 3.1 分流清晰的工作流图
明确将 **`waiting_approval`（待人工审批）** 与 **`escalated`（已转人工接管）** 在图结构上彻底分流，不再把失败草稿汇合到同一执行通道：

```text
新工单输入 (title, body)
  │
  ▼
[1. detect_duplicates] ── 指定快照/live 的 kb_index 混合查重（语义+词法），输出 Top-5 相似历史单
  │
  ▼
[2. classify_ticket] ──── 严格 4 分类 + 独立 is_duplicate/duplicate_of_number
  │                       + priority + module_tag + needs_clarification + confidence
  │
  ├── (needs_clarification=True) ──▶ [3a. draft_clarification] (追问模式，允许无 KB 引用)
  │                                          │
  │                                          ▼
  │                                  [5a. verify_clarification] (确认无捏造引用/无越权结论)
  │                                          │
  │                                          ├── (通过) ──▶ 进入 [6a. human_approval_gate]
  │                                          └── (失败) ──▶ 进入 [6b. escalation_handoff_gate]
  │
  └── (信息完整) ──▶ [3b. hybrid_retrieve] (中英混合检索 + RRF Top-6 证据白名单)
                          │
                          ├── (证据严重不足 insufficient_evidence) ──▶ [6b. escalation_handoff_gate]
                          │
                          └── (有候选证据) ──▶ [4. draft_grounded_reply] (输出结构化 claims + evidence_ids + quotes)
                                                    │
                                                    ▼
                                              [5b. verify_citations_and_faithfulness]
                                              (第1层：代码查非空/格式/白名单 ID；第2层：证据忠实度复核)
                                                    │
                                   ┌────────────────┼────────────────┐
                                   ▼                ▼                ▼
                             (失败且重试<2)   (超重试上限或        (两层通过且
                                   │          置信度<0.6)          置信度>=0.6)
                                   ▼                │                │
                            [5c. revise_draft]      ▼                ▼
                              (携带失败明细    [6b. escalation_   [6a. human_approval_gate]
                               回到步骤5b)      handoff_gate]      (LangGraph interrupt(),
                                               (draft_sendable     纯决策无外部副作用)
                                                =False, 仅允许          │
                                                交接/人工重写/驳回)     ├── Reject ──▶ 终态 rejected
                                                                        ├── Edit & Approve ──▶ 新版本+重验+重算载荷 ──▶ [7. execute_actions]
                                                                        └── Approve ──────────▶ 校验版本哈希一致 ──────▶ [7. execute_actions]
                                                                                                                             │
                                                                                                                             ▼
                                                                                                         [7. execute_actions] (按 action_executions
                                                                                                          幂等键逐项执行，仅限受信白名单目标)
```

> **前置查重设计说明**：查重先于分类，模型判重复时必须输出 Top-5 候选中的 `duplicate_of_node_id`（重复指向的原工单全局节点ID），服务端从候选映射 repo/number，不信任自由生成的编号。分类始终为 4 类。图为摘要，所有人工重写、交接、失败与核对路径以 3.4–3.5 为准。

#### 3.2 中英混合检索与实测消融策略
修正原设计“含中文就完全放弃英文词法通道”的缺陷（技术工单常含中英混合，如 `Depends 嵌套依赖报错 ValidationError`）：
1. **三路并行召回 + RRF（k=60）融合**：
   - **语义通道**：多语言 Embedding（`pgvector` 余弦相似度）；
   - **英文/代码符号词法通道**：抽取查询中的英文词项、函数名、报错类名与路径片段走 PostgreSQL `tsvector`（`ts_rank_cd`），无论查询是否包含中文均保持有效；
   - **中文/字符子串词法通道**：当查询包含中文字符时额外启用 PostgreSQL `pg_trgm`（`word_similarity`）。
2. **诚实实测验证**：明确承认 `pg_trgm` 是字符三元组匹配，不等同于中文分词。在 Phase 0 固定切块策略、候选数与 Embedding 模型后，分别在纯英文、纯中文、中英混合三组查询上实测对比纯向量 vs 纯词法 vs 混合 RRF 的 Recall@6 与 MRR，依据实测结果调整通道权重（并预留可选 Reranker 接口）。

默认每路取 20 个候选，RRF 分数为各通道 `1/(60+rank)` 之和（rank 从 1 开始，缺席计 0，默认等权）；知识检索按 evidence_id 去重取 6，查重按 Issue Node ID 聚合后取 5。并列按稳定 ID 排序，切块/语言抽取/候选数/权重/Reranker 开关写入配置版本；调优只用 eval_dev，holdout 不参与选择配置。检索 Recall@6 为每题检回的已标相关 evidence 数/该题全部相关 evidence 数再平均，MRR 取首个相关项倒数均值；没有已标相关证据的题不计此分母并披露数量。

#### 3.3 结构化草稿、两层核验与人工编辑重验闭环
1. **同一份可核验正文**：生成 JSON 含 `reply_mode`（回复模式：有据解答/追问/证据不足）、`claims[]`（草稿中的结构化实质结论数组），每个 claim 含 `statement`（单条实质结论文本） 与 `evidence[] = [{evidence_id, quote}]`。所有技术结论、代码、配置建议、适用版本与重复判定声明都必须在 claims 中；开头/结尾只能使用固定礼貌模板，不允许自由 `closing_note`（自由结尾附言，本设计禁用以防绕过核验） 绕过核验。程序从此对象渲染正文与引用，核验通过的正文不再改写；GitHub 的固定幂等 HTML 注释由程序在预览时添加，完整待发请求（含注释）同时展示并计入动作载荷哈希。保存渲染器版本、证据内容哈希、核验器版本和逐条结果。
2. **确定性核验**：`grounded_answer`（有据技术解答模式） 的 claims 非空，每条 claim 至少一条有效证据；ID 必须来自该线程固定知识版本的本次召回集合，quote 必须是对应冻结正文的原文子串（只允许预先规定的换行规范化）。不可只核对形如 `Issue #123` 的显示字符串。`clarification`（信息缺失追问模式） 用独立结构化 `questions[]`（追问模式下的结构化问题清单），允许空引用，但只可请求版本、复现步骤、环境等信息；任何技术断言仍须按解答规则核验。`insufficient_evidence`（证据不足禁发模式） 永不可发送给用户。
3. **语义忠实度核验**：独立低温核查器检查完整渲染正文是否遗漏 claim，以及每条 claim 与证据的支持关系，输出 `supported/partially_supported/unsupported/contradicted`。**每条实质结论都必须 supported**；部分支持、解析失败、超时或核查器不可用一律不通过，不能只看“核心结论”。clarification 也检查是否夹带未经支持的修复结论。原稿加最多 2 次定向重写（合计最多 3 个 AI 版本），每次完整重验；仍失败进入 `escalated`（已转人工接管），`draft_sendable=false`。核查器是带误差的判断，UI 只显示“来源已核验/忠实度检查通过”，不宣称技术结论绝对正确。
4. **置信度**：本版 `confidence_source='model_self_report'`，要求有限数值 `[0,1]`，缺失/非法按 0 处理；默认低于 0.6 转人工，阈值仅用 dev 调整并冻结。自评分不是正确概率，也不能覆盖任何核验失败。
5. **编辑先生成可审阅预览**：仅 gate_ready=true 且相应状态允许的 edit_reply/human_reply/handoff 可 prepare。`prepare_review`（编辑/交接预审与重验接口） 在数据库事务外完成新文本的 claim 提取、来源及全文忠实度重验、统一渲染、动作载荷重建，保存不可变 `triage_review_candidates`（人工编辑/交接预审候选表）（默认有效 10 分钟）。它绑定当前 `state_version/draft_version/gate_id`（状态版本号/草稿版本号/审批闸门ID），展示最终文本、目标、模式、核验失败原因与新载荷哈希。编辑中的本地文本不得点击原版“同意”；后端不接受只替换 `draft_reply`（渲染后的完整回复正文） 而沿用旧核验的请求。
6. **确认并发布新版本**：`edit_and_approve`（编辑草稿并同意执行） 或 `human_redraft`（转人工后人工重写草稿） 必须提交上述 candidate ID；最终审批事务检查基版本仍一致后才追加 `draft_version+1`，将正文、claims、citations、核验结果、草稿哈希与完整动作计划原子切到新版本。旧版本仅留审计，不再有发送资格。普通失败预览不改变当前持久化草稿，返回 422；成功新版本为 `verified_after_edit`（人工编辑后重验通过）。所有落库版本（包括初始失败的 AI 版本）均不可修改。
7. **人工覆盖**：只对人工编辑产生的新版本开放；操作者必须在看到具体失败及最终哈希后，显式提交 `human_override=true`、非空 `override_reason`（人工覆盖核验的必填原因说明） 和该 candidate 的载荷哈希，才可记 `human_overridden`（人工显式覆盖核验失败）。覆盖可承担来源缺失/忠实度风险，UI 不显示“核验通过”；它不能绕过目标、审批、幂等、输入转义或执行模式限制。`escalated`（已转人工接管） 的失败 AI 原版不能通过 override 直接发送；人工必须先重写为新版本并再次审批。人工覆盖样本不计为自动核验/自动答复成绩。

**动作计划是审批对象**：`action_payload`（待执行外部动作的规范JSON计划） 为规范 JSON，含 `approval_kind`（审批计划类型：对外回复或内部交接）、`execution_mode`（执行模式：演练dry_run或真实live）、`draft_version/draft_sha256`、受信配置版本以及有序 `actions[]`（动作计划中的有序外部操作列表）。每项含 `action_ordinal`（外部动作在计划中的串行顺序号）、类型、`target_id`（外部接收目标的白名单配置ID）、目标指纹（仓库 Node ID、测试 Issue Node ID 或 Webhook 配置版本）和完整消息/标签内容；Webhook 密钥只用引用，不进入预览/日志。标签来自配置允许集。原仓库 Issue 只作来源，真实执行必须显式映射到自有测试仓库的具体测试 Issue，绝不拿源工单编号拼写目标。人工临时输入无映射时只允许 dry_run。交接须预览一份 `approval_kind=handoff`、仅含内部 `handoff_notice`（仅发往内部群的交接通知动作） 的独立计划，不复用回复计划；批准时追加新审计版本保存固定模板交接通知与此计划（draft_sendable 仍为 false），保证已批准哈希不与旧不可变回复版本冲突。所有 gate 都有可展示的计划哈希；不可发送且未准备交接时可为 actions=[]。`execution_mode`（执行模式：演练dry_run或真实live） 创建时固定，dry_run 的外部动作不发任何 HTTP，写模拟回执并按相同状态机收敛；模型/同步等读取调用仍按正常预算执行。切到 live 必须新建任务并重新审批。

#### 3.4 审批与执行完整状态机表
| 当前状态 | 允许动作 | 前置校验条件 | 下一状态 | 外部动作约束 |
| :--- | :--- | :--- | :--- | :--- |
| `running`（后台执行中） | 图完成/异常/预算耗尽 | 线程锁、有效租约与截止时间；暂停状态只在 Checkpointer 已持久化 interrupt 后公布 | `waiting_approval/escalated/failed` | 无外部业务写入；初始草稿版本从 1 开始，证据不足可为空但不可发送 |
| `waiting_approval`（待人工审批） | `approve`（直接同意执行） | 通用审批条件 + reply 计划 + `draft_sendable=true` + 合格核验状态 | `approved`（已审批待执行） | 同事务冻结审批计划并建立动作账本，接口不直接发送 |
| `waiting_approval`（待人工审批） | `edit_and_approve`（编辑草稿并同意执行） | 有效新 candidate；重验通过或合规人工覆盖 | 新草稿版本并进入 `approved`（已审批待执行） | 只执行新版本计划 |
| `waiting_approval`（待人工审批） | `reject`（驳回终止） | 通用审批条件 | `rejected`（已人工驳回终止） | 不创建发送动作 |
| `escalated`（已转人工接管） | `human_redraft`（转人工后人工重写草稿） | 有效人工新 candidate；重验通过或合规人工覆盖 | 新版本、`running`（后台执行中）（短暂重建审批 gate）-> `waiting_approval`（待人工审批） | 原失败版本永不发送；新 gate 就绪后必须再次 approve |
| `escalated`（已转人工接管） | `escalate_handoff`（确认内部交接通知） | 有效 handoff candidate、内部目标有效 | 新 handoff 审计版本 -> `approved`（已审批待执行） | 仅内部交接通知；完成后 `handed_off`（已完成内部交接） |
| `escalated`（已转人工接管） | `reject`（驳回终止） | 通用审批条件 | `rejected`（已人工驳回终止） | 无发送 |
| `approved`（已审批待执行） | 执行器消费已提交审批 | 计划/版本/模式/目标指纹一致，持线程锁 | `executing`（外部动作执行中） 或 `failed`（执行失败终止） | 目标配置变更或失效时失败并取消 pending，不能静默改目标 |
| `executing`（外部动作执行中） | 逐动作推进/恢复 | 合格动作状态与账本抢占 | `completed/handed_off/needs_reconciliation/failed` | 全成功才完成；部分成功不回滚已发内容，保留回执 |
| `needs_reconciliation`（远端结果未知待人工核对） | `mark_succeeded/retry_if_safe/cancel` | 核对请求幂等、动作版本一致；见 3.5 | `executing`（外部动作执行中） 或终态 `completed/handed_off/failed` | 仅重试获准动作；取消或永久失败时剩余 pending 取消，主单 `failed`（执行失败终止） 并注明部分成功/远端未知 |
| `completed/handed_off/rejected/failed` | 查询 | 终态 | 不变 | 新业务操作必须新建任务，幂等重放只返回已存结果 |

通用审批条件：`gate_ready=true`，`gate_id`（当前人工审批闸门唯一ID）、`expected_state_version`（前端期望匹配的当前状态版本号）、`expected_draft_version`（前端期望匹配的当前草稿版本号） 与当前一致，`expected_action_payload_sha256`（前端展示并确认的动作计划哈希） 等于屏幕实际展示的计划（编辑/交接为 candidate 计划）。审批仅限 interactive 任务；`evaluation`（离线评测运行模式） 任务强制 dry_run、停在首次 gate 采样，禁用审批与真实执行。未列出的状态/动作组合统一 409，特别是 escalated 的 approve/edit_and_approve，以及 approved/executing 的再次审批。状态冲突 409、核验失败 422、未授权 401/403；不会以通用异常回退成 approve。

#### 3.5 审批并发锁、断点恢复与外部副作用幂等机制
1. **审批事务**：先规范化请求并算 `request_sha256`（请求体规范化后的SHA-256哈希）；同请求号同摘要返回持久化响应，同号不同线程/内容返回 409。事务中锁 `triage_runs FOR UPDATE` 后再次检查请求号（解决两个相同请求同时未查到记录的竞态），校验 3.4 条件与 candidate，再同时提交：草稿/批准计划、审批记录、需要的动作账本、`graph_commands`（持久化图唤醒与账本推进命令表）、状态与事件。全局请求号 UNIQUE 冲突时回滚并读取已存摘要决定重放或 409。`approve/edit_and_approve/escalate_handoff` 锁定 `approved_draft_version`（审批锁定的最终草稿版本号） 与 `approved_action_payload_sha256`（审批锁定的最终动作计划哈希）；`human_redraft`（转人工后人工重写草稿） 不建发送动作，预留 next_gate_id 并暂置 running/gate_ready=false（原 gate_id 保留到旧中断消费，Runner 构建新 gate 时才切换）；`reject`（驳回终止） 置 rejected。所有决策提交时清除 gate_ready；response_snapshot 是受理回执而非当前运行状态，重试后需 GET 取得最新状态。锁内没有模型调用或外部 HTTP。
2. **持久化图唤醒**：HTTP/MCP 不直接 `Command(resume=...)`。Runner 消费 `graph_commands`（持久化图唤醒与账本推进命令表），持同一线程的 PostgreSQL 会话级 advisory lock，使用相同 `thread_id`（单次分诊任务的全局线程唯一ID） 和持久化 Checkpointer。resume_gate 命令对应审批；核对后的 advance_ledger 命令直接调用 execute_actions 节点复用的账本执行实现，即使图已结束也可收敛业务状态，不会将核对误投给旧 interrupt。业务审批和 Checkpointer 不宣称同事务；可靠性来自命令账本与重启对账。每个 gate 只有一个稳定位置的 `interrupt()`，不得被 try/except 吞掉、条件跳过或在恢复时更改调用次序；中断前只有按 gate ID 幂等发布的本地版本（节点重入只复用记录，不得覆盖较新业务版本或已批准计划），不做外部业务写入。
3. **恢复读取真相源**：resume payload 仅带 `command_id/gate_id/interrupt_id` 作唤醒凭据，决策和批准载荷从业务库重读，不能信任 payload 或旧图状态里的草稿。gate 恢复后在图状态写 `applied_command_ids`（图状态中已消费的不重复唤醒命令ID集合），按业务决策路由：reject 结束，human_redraft 进入新 gate，其他已批准计划进入执行。Runner 观察到对应 checkpoint 后才标命令 applied。若崩溃发生在 checkpoint 后、命令标记前，重启检查 checkpoint 已应用标记并跳过重投；当前 interrupt 不匹配旧命令时绝不把旧 resume 投给新 gate。尚无新 checkpoint 时可重投相同命令；节点与账本必须幂等。已越过 gate 的图用普通 checkpoint 恢复继续，而非再次发 Command。业务已批准而图仍停旧 gate 时投递待办命令，不能降级覆盖为 waiting_approval。
4. **执行前与每项发送前重核**：仅 `approved/executing` 的指定已批准计划可执行；重读版本、载荷哈希、模式、目标指纹与白名单，配置改变就阻断。`execution_mode=dry_run` 只落模拟回执，绝不进入 HTTP Adapter。动作幂等键取规范 JSON 的 `thread_id/draft_version/action_ordinal/execution_mode` 的 SHA-256；此元组唯一且正文不可变，另核 `request_payload_hash`（外部动作请求体SHA-256哈希），同键不同内容一律报错。先生成幂等键、再附固定注释、最后计算完整请求和计划哈希，避免注释与载荷哈希相互依赖。实际内容存于账本，不靠重新生成模型输出重建。
5. **串行发送与抢占**：同线程图调用和动作执行共享 advisory lock；不因租约过期就并发重启仍活着的调用。动作按 ordinal 顺序；原子把 `pending/failed_retryable` 更新为 `in_flight`（外部请求发送在途） 并生成唯一 `attempt_id`（单次外部发送尝试的唯一标识ID）、有限 deadline，提交后才发送。结果更新必须同时匹配 attempt_id、抢占后的 action_version 与 status=in_flight；迟到回执只追加观察审计，不能覆盖已核对/取消状态；失去锁/数据库连接就停止新发送，未确认的在途请求进入核对。HTTP Adapter 禁止自动重试 POST。`succeeded`（外部动作执行成功） 永远复用回执，不重发；`in_flight`（外部请求发送在途） 不可直接再次抢占。
6. **未知结果一律保守**：断连、超时、5xx 或进程崩溃只要不能证明远端未执行，均为 `uncertain_timeout`（超时/断连致远端结果未知），主单 `needs_reconciliation`（远端结果未知待人工核对），停止后续动作。GitHub 评论附 `<!-- sg-idem:... -->`，可完整分页查找同标记且目标/作者/载荷一致的回执；**找到可确认成功，没找到不证明没发送**（旧请求可能仍在飞行、权限改变或读取延迟），不能据此自动重试。多个匹配结果也须人工核对。无反查能力的飞书 Webhook 同样不盲重。add_labels 只有目标契约可证明集合添加幂等且人工未改变意图时才可安全重试，不能把替换标签误作添加。
7. **确定失败与收敛**：仅在可证明请求未发送或目标明确拒绝且无副作用时标 `failed_retryable`（确认无副作用的可重试失败）；每项动作累计最多 3 次尝试（包括人工安全重试），1s/2s 退避，均计成本与期限，耗尽转 needs_reconciliation，此后只允许确认成功或取消。策略/目标失效等确定永久失败标 `failed_terminal`（永久失败不再重试），取消剩余 pending，主单 failed。所有动作成功后按批准计划类型进入 completed 或 handed_off；部分成功保留事实，不承诺撤销已发送内容。
8. **人工核对合同**：`reconcile`（人工核对未知动作接口） 必须提交幂等请求号、动作 expected version/attempt_id、resolution 与证据说明，在行锁下 CAS；同号不同内容 409。`mark_succeeded`（人工确认远端已送达） 需远端回执或人工明确确认已送达；`retry_if_safe`（凭确定未发送证据安全重试） 只允许已有确定未发送证据或远端有真实幂等保证的动作转回 pending；仅“暂未看到消息”不足以重试 uncertain_timeout。`cancel`（取消未完成动作并终止） 取消未完成动作并将主单 failed；远端是否送达仍未知时保留未知标记，不伪报“未发送”。每次核对后重算主状态；需要继续 pending 时写 durable 唤醒并回 executing。此接口不能改消息、模式或目标，新内容必须新建任务重新审批。

---

### 4. 核心流水线 2：`analytics_graph`（三层护栏只读 Text-to-SQL 数据分析子流程图）

```text
主管输入自然语言统计问题
  │
  ▼
[1. load_analytics_context] ── 注入 analytics.v_issues_stats / v_sync_coverage 视图定义
  │                            与当前数据口径（时间窗、筛选条件、未响应 NULL 规则）
  ▼
[2. generate_sql] ──────────── 生成单条 PostgreSQL SELECT 语句 + 推荐图表类型
  │
  ▼
[3. ast_whitelist_guard] ────▶ 第1关：sqlglot 全 AST 递归白名单校验
  │                            （单条只读 SELECT、封闭 AST、禁递归 CTE/锁定/INTO、最多200结果行+1哨兵行）
  │
  ├── (POLICY_VIOLATION 策略违规) ──▶ 立即阻断 + 记安全审计日志（不喂回模型反思）
  │
  └── (AST 合法) ──▶ [4. execute_readonly_sql]
                      第2关：专用最小权限账号 supportgraph_readonly + READ ONLY 事务
                            + statement_timeout=3s + 返回字节/列数硬上限 + 异常强制 ROLLBACK
                      │
                      ├── (成功) ──▶ [5. summarize_analytics] ──▶ 返回表格 + 图表 JSON + 结论 + 强制统计口径声明
                      │
                      └── (错误)
                            ├── (权限/策略拒绝) ──▶ 立即阻断（不喂回模型）
                            └── (语法/列名错误且 retry_count < 2)
                                  └──▶ [4b. sanitize_error & reflect_fix_sql]（先脱敏再交模型修正）
```

#### 4.1 数据库级最小权限落地（PostgreSQL 16 初始化 SQL 契约）
仅用于本项目独占数据库 `supportgraph`。迁移所有者 `supportgraph_owner`（PostgreSQL数据库对象迁移所有者NOLOGIN角色）、应用运行角色、同步角色、评测推理/评分角色与分析角色分开；运行角色不拥有表、不继承或可 SET ROLE 到 owner/其他特权角色。初始化先创建统计行表和**显式列**视图，再执行 GRANT；密码通过迁移工具参数传入，以下占位不可直接当明文配置。
```sql
-- 由管理连接执行；owner 与所需对象已由迁移建立
CREATE SCHEMA IF NOT EXISTS analytics AUTHORIZATION supportgraph_owner;
REVOKE CREATE, TEMPORARY ON DATABASE supportgraph FROM PUBLIC;
REVOKE ALL ON SCHEMA public FROM PUBLIC;
REVOKE ALL ON SCHEMA analytics FROM PUBLIC;

CREATE ROLE supportgraph_readonly LOGIN PASSWORD '<env_secret>'
  NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT NOREPLICATION NOBYPASSRLS;
GRANT CONNECT ON DATABASE supportgraph TO supportgraph_readonly;
ALTER ROLE supportgraph_readonly SET search_path = pg_catalog, analytics; -- 固定只搜索系统目录与analytics只读视图
ALTER ROLE supportgraph_readonly SET default_transaction_read_only = on; -- 默认强制只读事务，禁止任何写操作
ALTER ROLE supportgraph_readonly SET statement_timeout = '3000ms'; -- 单条SQL超过3秒强制中断
ALTER ROLE supportgraph_readonly SET lock_timeout = '1000ms'; -- 等锁超过1秒直接失败
ALTER ROLE supportgraph_readonly SET idle_in_transaction_session_timeout = '5000ms'; -- 事务空闲超过5秒自动断开
ALTER ROLE supportgraph_readonly SET work_mem = '16MB'; -- 限制单次排序/哈希内存上限，防资源耗尽

REVOKE ALL ON ALL TABLES IN SCHEMA public, analytics FROM PUBLIC, supportgraph_readonly;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA public, analytics FROM PUBLIC, supportgraph_readonly;
REVOKE ALL ON ALL ROUTINES IN SCHEMA public, analytics FROM PUBLIC, supportgraph_readonly;
-- 默认权限必须针对实际创建对象的角色；函数 PUBLIC 默认授权需在全局层回收
ALTER DEFAULT PRIVILEGES FOR ROLE supportgraph_owner
  REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;
ALTER DEFAULT PRIVILEGES FOR ROLE supportgraph_owner IN SCHEMA public, analytics
  REVOKE ALL ON TABLES FROM PUBLIC, supportgraph_readonly;
ALTER DEFAULT PRIVILEGES FOR ROLE supportgraph_owner IN SCHEMA public, analytics
  REVOKE ALL ON SEQUENCES FROM PUBLIC, supportgraph_readonly;
GRANT USAGE ON SCHEMA analytics TO supportgraph_readonly;
GRANT SELECT ON analytics.v_issues_stats, analytics.v_sync_coverage TO supportgraph_readonly;

-- 在独占数据库回收已知可被 SELECT 调用的危险/资源消耗能力的 PUBLIC 权限
REVOKE EXECUTE ON FUNCTION pg_catalog.pg_sleep(double precision),
  pg_catalog.pg_sleep_for(interval), pg_catalog.pg_sleep_until(timestamp with time zone),
  pg_catalog.set_config(text,text,boolean),
  pg_catalog.query_to_xml(text,boolean,boolean,text)
  FROM PUBLIC, supportgraph_readonly;
```
视图由 NOLOGIN owner 拥有，采用默认 owner 权限查询底表（不要设 `security_invoker=true` 后再把底表授权给分析账号）；视图定义不得包含用户可调用的自定义/SECURITY DEFINER 函数或秘密列。应用及同步角色按迁移清单单独授予所需表/扩展权限；如需被回收的函数，逐签名仅授给确实需要的角色。未来对象若由其他 creator 创建，也必须配置该 creator 的默认权限。禁止给分析角色任何角色成员关系、CREATE/TEMP、业务表/快照行表直接 SELECT、自定义函数执行权或 `pg_read_all_data/pg_monitor/pg_read_server_files/pg_execute_server_program` 等预置角色。

内置函数及操作符存在重载与 PUBLIC 授权，单独 `REVOKE ... FROM supportgraph_readonly` 不能覆盖 PUBLIC 继承权限；不能声称数据库账号自身禁用所有内置能力或隐藏系统目录元数据。数据库层保证业务数据/列和写权限隔离；**任意 SQL 的函数、类型、操作符和目录访问限制由下述强制编译器完成**。初始化权限检查以分析账号直接连接验证业务表、Checkpointer、底表、新建对象及高危文件函数均不可用，验证上述回收函数执行被拒；同时经执行 Interface 验证非白名单函数/系统目录一律拦截。任何权限探测失败均阻止启动分析功能。

#### 4.2 应用层 `sqlglot` 全 AST 递归白名单规则
执行模块只有 `validate_compile_execute(sql(模型生成SQL), trusted_context(受信只读上下文))` 这一个 SQL 入口，校验不是调用方可选步骤。模型原 SQL 永不直接交给驱动；锁定 `sqlglot` 版本，以 PostgreSQL 方言解析 -> scope/类型解析 -> 封闭 AST 校验 -> 从受支持 AST 重新生成 PostgreSQL SQL -> 重解析校验，遇到未知节点/参数/解析警告或方言转换失败即拒绝，不做“尽力执行”。
- **语句/结构**：恰好一条查询；允许 Select、非递归 CTE、派生/标量子查询、受控内/左连接及由合法查询组成的 Union/Intersect/Except。拒绝全部写入、DDL、COPY、DO、CALL、SET、SHOW、EXPLAIN、INTO、锁、递归 CTE、表函数、LATERAL、窗口函数、采样、扩展命令及动态 SQL。每类 AST 的允许参数在版本化策略文件列全；未列出的一律拒绝。
- **表与列按作用域解析**：实际关系只可解析为 `analytics.v_issues_stats` 与 `analytics.v_sync_coverage`；非限定名在编译时规范化成这两个全名。CTE/子查询别名按作用域解析，不能凭全局“出现过别名”放行同名实体表；列必须属于已解析关系的显式列或可追溯投影。拒绝歧义列、系统列、复合行转文本、任意 schema/catalog 限定和不透明 record。`*` 只允许 `COUNT(*)`，其他星号必须拒绝，不因新增视图列而扩大读取范围。
- **函数封闭集合**：仅允许 `COUNT/SUM/AVG/MIN/MAX/ROUND/COALESCE/NULLIF/DATE_TRUNC/EXTRACT/PERCENTILE_CONT/LOWER/UPPER/LENGTH/SUBSTRING/CAST`。逐项限定参数个数、输入/输出类型与修饰符；`PERCENTILE_CONT` 仅允许数值百分位 `[0,1]` 和合法 WITHIN GROUP 排序表达式。函数只映射到确定的 pg_catalog 内置签名或专用 SQL 语法（COALESCE/NULLIF/CAST/EXTRACT）；拒绝用户 schema、同名自定义函数、任意函数装饰器、表值函数以及 sqlglot 无法识别的 Anonymous 调用。`CAST` 仅可在 `boolean/integer/bigint/numeric/double precision/text/date/timestamp/timestamptz/interval` 间做已允许转换，拒绝 `regclass/regproc/regtype`、自定义类型与隐式对象查找。
- **表达式封闭集合**：仅允许已知原生标量上的比较、布尔、算术、NULL 检查、CASE、IN/BETWEEN、常量与受控参数；日期运算只能使用可信 `as_of_timestamp`（统计时间窗的统一UTC基准时间点） 参数与固定 interval。拒绝自定义/限定操作符、自定义 COLLATE、任意类型构造与未知隐式转换；常量/参数限制类型和长度。`now/current_timestamp/current_date` 不取数据库实时时钟，语义解析阶段用同一可信时间锚点替换后校验。数据库 `search_path`（PostgreSQL默认Schema搜索路径变量） 固定 pg_catalog 在先，账号无临时对象创建权。
- **资源与结果上限**：SQL 文本 <=16 KiB、AST 节点 <=500、嵌套 <=8、关系引用总数 <=8（各子查询累计）；最多返回 20 列、200 行、256 KiB UTF-8 序列化结果。没有更小显式 LIMIT 时编译为 LIMIT 201，以第 201 行检测越界；超限返回 `result_limit_exceeded`（查询结果超过200行上限的错误码），不把前 200 行当完整统计结果/正确答案。显式 Top-N 需 `1<=N<=200` 且冻结排序/并列规则；LIMIT ALL、负数、任意 LIMIT/OFFSET 表达式拒绝，OFFSET 整数 <=10000。使用有界游标拉取，逐行检查字节，单元格超限也中止；LIMIT 不替代数据库计算时限。
- **连接执行合同**：专用分析连接池不与业务池混用；每次 `BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY`，由可信代码 `SET LOCAL` 固定 search_path、UTC timezone、3s statement_timeout、1s lock_timeout、统计快照 ID。驱动只能执行编译后的单条查询，不接受模型设置语句；异常、超时、取消均 ROLLBACK，连接状态不明则销毁，不带残留 GUC/事务归池。权限/策略错误不反思；只有可修复语法/字段问题脱敏后最多重写两次且**每次从 AST 重新过关**。超时/资源/预算错误直接返回，不自动重跑昂贵 SQL。

重解析校验仅对编译器内部已记录的哨兵注入允许外层 LIMIT 201；用户 SQL 自带 LIMIT 201 仍按超限拒绝，调用方不能提交该内部标记。分析总 deadline 默认 120s，含生成/反思/总结及排队；预算/总期限耗尽即返回明确错误。错误脱敏只给错误类别及允许字段提示，不将原数据库对象名、连接串或驱动堆栈送回模型。

日期/时间常量只接受经可信解析器校验的有限 ISO 值，interval 只接受有限的数量与允许单位；禁止通过 `CAST('now' AS timestamp)`、today/tomorrow/yesterday 等相对字面量偷读实时时钟。策略错误与可修复 schema 错误在执行前区分：非白名单关系、函数、类型或语法结构直接 policy_violation；已解析为允许视图的未知列/拼写错误可按 syntax_or_schema 返回白名单字段提示修复，但该 SQL 仍绝不执行。

#### 4.3 统计口径与样本偏差约束
- **默认全量时间窗采集**：针对统计窗口同步全量目标 Issue（含未关闭、未回复工单），`first_response_seconds`（首次维护者响应耗时秒数） 未响应时保持 `NULL` 而不填 `0`；涉及响应时长的问题同时查询并输出 `replied_count`（已获得维护者回复的工单数）、`unreplied_count`（尚未获得维护者回复的工单数） 及 `unreplied_rate`（未响应工单占比）。
- **筛选子集强制披露**：若因 API 配额限制仅同步部分样本，页面顶部与 `summarize_analytics`（生成统计结论的LangGraph节点） 结论必须强制附带 `v_sync_coverage`（同步覆盖口径只读视图） 的时间窗、筛选条件与样本量声明，严禁宣称为“全仓库统计”。
- **时间与来源口径明确**：默认时间窗以 `created_at`（记录或工单创建时间） 为基准（涉及关闭量则显式注明按 `closed_at`（工单关闭时间））；`source_type`（来源类型：issue工单或discussion问答）（`issue` vs `discussion`）默认区分统计，合并时须在结果中明示。

#### 4.4 统计数据快照与查询绑定（在线和 SQL 评测共用）
- 每次同步先写 staging，分页完成后原子发布不可变 `analytics_snapshot_id`（冻结统计分析快照ID） 与行集合；覆盖不完整仍可发布但 `coverage_status=partial`，附筛选/截断原因。运行开始解析指定版本（在线默认最新已发布版本），生成 SQL、执行、总结与评分始终使用此版本，绝不让 benchmark 的 snapshot_id 只是报告标签。
- 两个 analytics 视图都从冻结统计表读取，并在视图定义中强制 `analytics_snapshot_id = current_setting('supportgraph.analytics_snapshot_id', true)`；该值由可信代码在同一只读事务 `SET LOCAL`，视图不暴露可跨版本选择的快照列。参数缺失/ID 不存在在执行前报 `invalid_snapshot`（统计快照参数缺失或不存在错误码）。只读账号不能读底表，模型不可调用 current_setting/set_config，也不能改受信上下文。`v_sync_coverage`（同步覆盖口径只读视图） 同样绑定该 ID，计数与数据不能来自不同版本。benchmark 的 as_of_timestamp 必须等于该快照元数据锚点，否则拒绝启动，不能只改问题时间却复用不匹配的首响数据。
- HTTP/MCP 的受信 `source_scope=issue/discussion/all` 默认 issue；视图再按由可信代码 SET LOCAL 的 `supportgraph.source_scope` 过滤（issue/discussion 精确相等，all 才包含两者）。scope 参数不可由生成 SQL 改写，问题要求其他来源时控制台需显式切换。覆盖视图按 repo/source_type 分行，披露 `source_type/as_of_timestamp/coverage_status/observation_start/end`；合并时明确显示 all，不能在摘要中冒充纯 Issue 统计。
- 所有统计窗口为 UTC `[start,end)`，“最近 90 天” = `[as_of_timestamp - interval '90 days', as_of_timestamp)`；首响按首次符合维护者代理规则且不晚于锚点的评论计算 `(reply_at-created_at)` 秒数，未响应保持 NULL。平均/中位数只针对已回复样本，同时显示全部工单数、replied/unreplied 数量与比例；空集合均值/比例为 NULL，不填 0。
- 运营默认只统计 Issue，Discussion 显式另选；其 answered 状态不得当成 closed，两者分别记录 `source_state/is_answered`。关闭量指该快照中 `closed_at`（工单关闭时间） 落窗的工单数，不声称统计所有反复关闭事件；需要历史状态却无可重建事件时拒绝该问题或披露不可用，不用当前状态冒充历史状态。
- GitHub 多页采集不是原子仓库快照：记录 `observation_start/end`（同步观测起止时间）、`as_of_timestamp`（统计时间窗的统一UTC基准时间点） 和规则版本，回答说明“该次已同步快照”。自动类别/模块来自版本化规则而非人工真值，所有 Bug 排名附“按规则标签归类”说明。`complete`（同步采集完整） 仅表示配置范围内分页和评论抓取全部完成，不代表仓库外的全量业务。
- coverage 另存 `coverage_axis/coverage_filters`（例如只覆盖 created_at 窗口）。若问题按 closed_at 统计而快照未包含窗口前创建、窗口内关闭的老工单，不能宣称关闭量全仓库覆盖：同步补齐该维度，或明确限为已采创建 cohort 并要求用户接受此口径；否则返回 `scope_not_covered`（提问超出快照覆盖范围错误码）。SQL 基准题只使用实际覆盖的语义范围。
- 总结器只接收已验证列/行与可信 scope_metadata；数值和图表只引用实际结果，禁止无数据补全趋势或因果。无结果、超限、执行失败时明确展示该状态，不调用模型编造结论；报告中不把表格正确自动等同于自然语言结论正确。

---

### 5. 后台任务生命周期、SSE 恢复合同与对外接口

#### 5.1 后台任务执行器与重启自愈（单执行者模型）
适合本地 Docker Compose 单节点运行，不额外引入 Celery/RabbitMQ：
- Compose 固定一个 FastAPI 进程、一个受控 `TriageTaskRunner`（单进程后台分诊任务调度与恢复执行器）（禁止多 uvicorn worker 和执行期热重载）；信号量最多并行 4 个不同 thread。同线程所有图调用与副作用持 3.5 的会话 advisory lock，不依赖内存信号量保证恢复互斥。
- `POST /api/triage` 先事务提交 runs 与 accepted 事件再返回 202；Runner 周期扫描未领取 running 记录及 graph_commands，进程内 `create_task` 仅作唤醒提示，不承担可靠投递。断连/关页面不取消已受理任务。支持 `triage_request_id`（发起分诊请求的客户端幂等唯一号） 幂等，重复同内容返回原 thread，不同内容 409。
- 领取时写 worker ID、30s 租约，每 10s 心跳；首次分析默认总 deadline 120s（含重试/备用模型/退避），到期停止新调用、无副作用阶段标 failed。模型请求各有更短超时和调用预算。等待人工的时间不计运行 deadline，已持久化 interrupt 后释放租约/锁；审批恢复阶段另有 120s deadline，每项外部调用默认 10s，未知结果按 3.5 核对。
- 每 10s watchdog 与启动恢复均扫描 `running/approved/executing`、未完成命令和过期 in_flight。只有获得线程锁才接管；锁仍被活进程持有时不并发恢复，达到 deadline 后由原 Runner 取消并收敛，无法取消则报告健康故障，禁止第二次发送。
- **重建顺序**：先读取业务审批/账本，再比对 checkpoint。当前 gate 已有有效决策或未应用 graph command 时，不得被旧 interrupt 反写成 waiting_approval（历史 gate 的已应用审批不阻止新 gate 就绪）；approved 恢复投递，executing 只推进未完成账本，过期 in_flight 必须核对。没有审批时，已持久化 interrupt 才设 `gate_ready=true` 并公布 waiting_approval/escalated。图尚无持久化 gate 的纯分析中断可从 checkpoint 幂等恢复一次；仍失败或状态无法解释则 failed（`worker_restarted/state_inconsistent`），不能一直 running，也不能猜测“已批准”。
- rejected/failed 等业务终态优先，旧图不得重启发送；未应用 reject 命令仍可被消费以关闭悬挂图。needs_reconciliation 保持人工暂停，不因重启转自动重试。人工重写后通过旧 gate 消费决策、持久化新 gate 再展示 waiting_approval；待建 gate 的 running 阶段只能查询、不能审批；needs_reconciliation 的核对接口不依赖 gate_ready。

#### 5.2 SSE 实时流与断线恢复合同
- 以带令牌头的 `fetch` 流读取（原生 EventSource 不能设置自定义认证头，不把令牌塞 URL）。每次连接在一个一致读事务中读取完整当前状态与线程事件高水位 `H=last_event_seq`（高水位=当前线程最新已提交事件序号），**首帧必为 state_snapshot**，包含 `state_version/high_watermark=H/reset`（状态版本/事件高水位/是否需重置时间线），该帧不写 SSE id，避免覆盖审计回放游标。
- 若 Last-Event-ID=`L` 有效且仍保留历史，首帧后发送 `(L,H]` 作为 `replayed=true` 的审计事件，只追加时间线，客户端不得用它覆盖刚取得的当前状态；随后 tail 严格 `event_seq>H`。无游标、游标过期或大于 H 时 `reset=true`，直接从 H 之后继续，不承诺被清理历史仍可回放。事件默认保留 7 天，活动任务与最后快照至少保留到任务结束；运行业务状态不依赖事件保留。
- tail 按数据库序号查询，发布订阅通知仅用于唤醒；订阅与读快照间的提交不会遗漏。事件与对应业务更新在同一行锁事务提交，客户端按 `(thread_id,event_seq)` 去重；新状态事件只接受更大的 state_version，同版本节点日志只更新时间线。任意断线后以新快照重建，不能靠本地事件猜最终审批状态。
- 每 15s 心跳；观察到终态、needs_reconciliation，或 gate_ready=true 的 waiting_approval/escalated 时，先读完截至最新高水位的已提交事件，再发 `stream_closed {reason,last_event_seq,state_version}`。客户端收到后主动关闭、停止自动重连，后续审批/核对受理后重新建立流；非预期断线指数退避重连并携带最后已处理事件号。SSE 断开不取消任务。

#### 5.3 FastAPI HTTP / SSE 接口清单
| 方法与路径 | 用途 | 关键入参 / 返回契约 |
| :--- | :--- | :--- |
| `POST /api/sync` | 触发增量同步或创建冻结评测快照 | 入参：`repo`（目标GitHub仓库名）, `max_issues`（单次同步拉取的最大工单数量上限参数）, `include_discussions`（同步时是否一并拉取GitHub Discussions问答参数）, `create_snapshot?`（可选是否同时创建冻结评测快照）；返回同步任务 ID 与覆盖元数据 |
| `GET /api/issues` | 查询本地工单列表（支持按快照/口径筛选） | 查询参数：`snapshot_id?`（可选快照ID）, `split?`（可选数据集划分）, `category?`（可选4分类）, `state?`（可选开关状态）, `limit`（分页条数）, `offset`（分页偏移量） |
| `POST /api/triage` | 发起异步工单分诊 | `{triage_request_id(分诊请求幂等号), issue_id(工单内部ID)}` 或 `{triage_request_id(分诊请求幂等号), title(工单标题), body(工单正文)}`，可选受信知识版本；默认 dry_run，live 模式须显式选择已有测试目标映射；202 返回 thread_id、当前状态和固定模式/知识版本 |
| `GET /api/triage/{thread_id}/events` | SSE 实时流（支持 `Last-Event-ID`（SSE断线重连时携带的最后已收事件序号请求头） 重连） | 首帧必推 `state_snapshot`（SSE连接首帧推送的完整状态快照事件），后续推送 `node_start`（节点开始）, `node_end`（节点结束）, `fallback_used`（触发备选模型降级）, `waiting_approval`（待人工审批）, `escalated`（已转人工接管）, `completed`（全部动作已完成）, `needs_reconciliation`（远端结果未知待人工核对）, `error`（异常报错） |
| `GET /api/triage/{thread_id}` | 查询完整状态、审批材料与账本 | 返回 status/state_version、gate_id/gate_ready、draft_version/正文/核验报告、当前 action_payload 及哈希、execution_mode、knowledge_context_id、actions（含 action_version/attempt_id/回执）与成本/延迟；令牌和 Webhook 秘密始终不返回 |
| `POST /api/triage/{thread_id}/prepare-review` | 编辑/重写/交接预览，事务外完整重验 | `{expected_state_version(期望状态版本), expected_draft_version(期望草稿版本), gate_id(当前审批闸门ID), kind(预览类型), edited_reply?(可选人工编辑正文)}`；kind 为 edit_reply/human_reply/handoff；返回 candidate_id、最终文本/计划/哈希、核验及 override_required，不执行任何发送 |
| `POST /api/triage/{thread_id}/approve` | 并发安全审批 | `{approval_request_id(审批请求幂等号), gate_id(当前审批闸门ID), expected_state_version(期望状态版本), expected_draft_version(期望草稿版本), expected_action_payload_sha256(期望动作计划哈希), decision(审批决定), candidate_id?(可选预审候选ID), human_override?(可选是否人工覆盖), override_reason?(可选覆盖原因), comment?(可选审批备注)}`；decision 为 approve/edit_and_approve/reject/escalate_handoff/human_redraft，语义见 3.4；返回已存受理结果并异步推进图，冲突 409，核验失败 422 |
| `POST /api/triage/{thread_id}/reconcile` | 动作核对或有证据的安全重试 | `{reconciliation_request_id(核对请求幂等号), action_id(动作ID), expected_attempt_id(期望尝试ID), expected_action_version(期望动作版本), resolution(核对结论), note(核对说明), receipt_or_evidence?(可选远端回执或证据)}`；resolution 严格 mark_succeeded/retry_if_safe/cancel，见 3.5；不得修改已批准内容 |
| `POST /api/kb/search` | 知识库三路检索对比调试 | 入参：`{query(检索问句), top_k(返回条数), snapshot_id?(可选快照ID), lang?(可选语言筛选)}`；返回 `vector_hits`（语义向量通道召回结果列表）, `lexical_hits`（字面词法通道召回结果列表）, `rrf_hits`（RRF融合重排后的最终召回列表） |
| `POST /api/analytics/query` | 执行只读自然语言分析 | `{question(自然语言统计问题), analytics_snapshot_id?(可选统计快照ID), source_scope?(可选来源范围)}`；返回固定 snapshot/as_of、编译 SQL、error_class/retry_history、columns/rows、chart_type、可信 scope_metadata 与 summary |
| `GET /api/telemetry/summary` | 获取评测报告与全口径成本延迟汇总 | 返回指定快照 Eval 指标、成本/延迟明细与覆盖率 |

#### 5.4 MCP Server（5 个轻量工具，复用同一套 FastAPI 受信服务）
`src/supportgraph/mcp_server.py` 作为宿主机轻量 `stdio` 客户端，携带本机 `X-SupportGraph-Local-Token`（本地API访问鉴权请求头密钥） 调用本地 FastAPI（共享限流、状态机与审批锁）：
1. `triage_issue(title(标题), body(正文), triage_request_id(请求幂等号), wait_timeout_sec(等待超时秒数)=30)`：固定 dry_run，POST 后有界等待最多 60s；到达任一人工暂停/终态即返回实际状态（包括 failed），超时返回实际状态与 thread_id，不能把已失败任务写成 running；用 get_triage_status 续查；
2. `get_triage_status(thread_id(分诊线程ID))`：随时查询挂起或超时分诊任务的最新状态、草稿版本号与动作执行回执；
3. `approve_triage(operation(操作类型prepare或decide), thread_id(分诊线程ID), ...)`：operation=prepare 时调用 prepare-review 返回完整 candidate；operation=decide 时字段与 HTTP approve 完全相同，必须显式提供版本、gate、计划哈希与请求号。prepare 不隐式 approve，MCP 输出将最终待确认内容交用户确认后才能 decide；本工具不自动确认模型自己的编辑。核对仅通过控制台/HTTP，不伪称 MCP 可处理未知发送结果；
4. `search_kb(query(检索问句), top_k(返回条数)=5, snapshot_id?(可选快照ID))`：调用双语混合检索；
5. `query_analytics(question(统计问题), analytics_snapshot_id?(可选统计快照ID), source_scope(来源范围)="issue")`：调用只读 Text-to-SQL，返回固定快照与统计口径。

---

### 6. 离线评测协议与评分标准

#### 6.1 工单分诊与问答评测（`evals/run_triage_eval.py`）
- **输入隔离**：严格锁定 `eval_snapshot_id`（冻结评测快照ID），只传入原始问题字段，禁止读取标签与历史回复。
- **运行方式**：`run_kind=evaluation`，使用冻结 eval_inputs 与 KB；模型推理进程无 GT 权限，独立 scorer 只能在输出封存后合并 GT。到首次审批/转人工 gate 即取最后一个 AI 版本计分，不人工编辑/覆盖、不真实发送。所有 N 个样本（含解析失败、超时、预算中断）均留在报告；只有预先冻结的排除清单可减少样本，不能按模型表现事后删题。
- **评测指标与口径**：
  1. **4 分类 Macro-F1**：固定 4 个类别的 F1 算术平均（不是 micro-F1）；每类 F1=2TP/(2TP+FP+FN)，零分母记 0；解析失败/未分类计对应真实类别 FN，同时报告失败数。报告逐类 Precision/Recall/F1/支持数，若某类没有真实样本则注明总体值不可与完整四类 benchmark 直接比较；
  2. **重复查重 Recall@5**：仅在 `gold_is_duplicate = true AND canonical_in_kb = true` 的确认样本上计算，强制输出分母数及跨仓库/撤销/指向 PR/原单不在库等排除样本数；
  3. **引用与忠实度分离统计**：
     - 引用来源有效率 = 满足 ID/版本/quote 校验的引用条目数 / 全部输出引用条目数；分母 0 为 N/A，不等于 100%。另报“全部引用合格的非空解答草稿数 / 全部解答草稿数”，让空引用草稿计失败；初稿与最后 AI 稿分开计，不能用重写后的成绩掩盖初稿问题；
      - 空/畸形/捏造引用拦截率分别在预先冻结、已知违规的各子集计算 `被阻断数量/注入数量`；同一 claim 内重复 evidence ID 去重后计引用条目。重试修复率为初稿核验失败、有限重写后自动通过的样本数/全部初稿失败数（分母 0 为 N/A），人工覆盖不算修复；
     - 证据支持率 = 独立评分器判 supported 的实质 claims 数 / 全部解答 claims 数（部分支持计不通过、分母 0 为 N/A）；运行时核验器的通过率另报，不能用其自己判自己作为真实忠实度成绩。缺少 claim 的实质正文按漏检失败计，人工抽查与 1–5 分量表使用同一盲评样本；
     - 转人工率 = escalated 数 / N，另报 failed/N 与 clarification/N。**AI 有效解答覆盖率** = 最后 AI 稿为 grounded_answer、两层通过且参考要点得分 >=4 的 gold_answerable 样本数 / 全部 gold_answerable 样本数；分母 0 为 N/A，clarification、人工覆盖、失败不计解答成功。另报“可审批解答数/N”以识别对 answerability 的误判。clarification 仅在 gold=needs_clarification 且确实询问必要信息时计路由正确，不算技术解答覆盖；
  4. **答案要点对齐分（1–5 分量表 + 人工盲评复核）**：
     - `5 分`：完整覆盖参考答案所有核心要点，无技术错误且可操作；
     - `4 分`：覆盖核心要点，仅有次要细节遗漏，无错误建议；
     - `3 分`：大方向正确，但缺少关键前提/步骤或信息笼统；
     - `2 分`：仅部分相关，遗漏主要解决方案或包含误导内容；
     - `1 分`：完全错误、偏题或编造不存在的 API/配置。
     - 此量表针对技术解答。无解答、转人工或失败不强行填 1 分，另计未回答并影响覆盖率；同时报告有解答条件下的均分及样本数。若采用固定版本 LLM-as-a-Judge，分层抽取全部 N 的 **ceil(20% * N)**（至少 1）人工盲评，包含解答、追问、转人工及失败，报告抽样种子/数量和可评分部分的加权 Cohen's Kappa 或 MAE；一致性不可计算时报 N/A 与原因。

#### 6.2 SQL 结果正确性评测协议（`evals/run_sql_eval.py`）
- **25 题冻结基准集（`evals/datasets/sql_benchmark.yaml`）**：每题固定 `question_id/question_text/analytics_snapshot_id/as_of_timestamp`、统计行集合和 metadata 哈希、人工校验 reference_sql、expected_result 与 comparison_spec（列语义、order_sensitive、Top-N tie_breaking、float_tolerance、NULL 与 0 严格区分）。模型、参考 SQL 与结果评分经 4.4 的同一视图绑定读取同一冻结数据，测试期间同步不得改变结果。参考题不能用于生成 prompt 示例；调 SQL 生成器另用 dev 题。25 题为目标，实际不足必须披露。
- **双轨核心指标**：
  - `Execution Success Rate` = 完成执行并完整返回合法大小结果的题数 / 全部有效业务题数（首次 vs 最多两次反思后）；
  - `Result Correctness Rate` = 与 expected_result 语义相等的题数 / 同一题集总数，失败/被护栏拒绝/超限均计不正确，不能只对执行成功题计分。无序结果按保留重复行的多重集合比较，数值按冻结绝对/相对容差，时间统一 UTC；并列按固定 secondary key 或预先定义的可接受集合判定，不排序后丢重复行。
- 已生成但能执行的错误结果不会触发线上反思（线上没有标准答案）；“反思后”只包含真实执行错误驱动的尝试，禁止用 gold 结果指导重试。安全攻击集单独统计，不与业务题分母混合；自然语言 summary 的事实正确率另人工抽检，不把结果正确率冒充整段回答正确率。
- **反例与安全单测**：构造“语法合法能执行、但时间窗或分组维度错误”的 SQL 验证评分器必判不正确；构造绕过提示词直接调用 SQL 执行模块的攻击用例（非白名单表、CTE 注入、`pg_sleep`、`pg_catalog`、`SELECT INTO`、`FOR UPDATE`、超时回滚后连接复用）验证 100% 拦截。

#### 6.3 全口径成本、延迟与可复查元数据
每次评测产出持久化 JSON + Markdown 报告，必须包含：`eval_snapshot_id`（冻结评测快照ID）、`manifest_sha256`（快照清单SHA-256校验哈希）、主/备模型精确版本号、Judge 模型版本、各维度样本分母与排除数、以及涵盖**主模型 + 备选模型 + 重试 + 忠实度校验**全部调用的总 Token、总费用（CNY）与 P50/P95 延迟，并附基础模型预训练污染边界声明。

同时记录代码 commit、prompt/核验/检索/SQL 策略版本、统计快照哈希、随机种子与运行配置。Token/费用涵盖查询 Embedding、失败/取消且可能计费的调用、独立评分 Judge；同步建库费用和评分费用单列，不混入单次分诊推理费用。供应商未返回计费信息时标 unknown/估算，不填 0；记录价格版本、币种和换算时间。离线延迟从请求受理到最后 AI gate/failed（含排队、重试与核验），不含人工等待；外部执行延迟另报，P50/P95 在完整样本集计算并披露失败，不能只选成功样本。

---

### 7. 稳定性、版本化缓存与异常处理
- **主备模型自动切换（`LLMGateway` 统一模型路由网关）**：统一封装主模型与备选模型，遇到超时、`429` 或 `5xx` 自动指数退避切换，记录 `fallback_triggered = true` 并合并计入总成本；内置日预算/单任务预算熔断。
- 每次模型调用前在 Postgres 原子预留按输入上限、max_output_tokens 和版本化价格估算的预算，调用后结算，防止四个并行任务同时花掉同一余额；价格或计费未知时明确记录，严格预算模式拒绝新增未知费用调用。所有入口限制请求体 <=256 KiB、工单正文 <=64 KiB、标题 <=512 字符、检索 top_k 为 1–50；实际模型上下文分配遵守版本化 token 上限，截断须显式记录，不能悄悄改变冻结评测输入。
- **Redis 限流与版本化缓存**：入口接入限流；Embedding 键为 `emb:{provider}:{model_revision}:{dim}:{normalizer_version}:{sha256(normalized_text)}`，检索结果键另含 knowledge_context_id、检索配置版本与查询哈希。模型别名指向新版本时不得复用旧向量。Redis 只作限流/缓存，不持有唯一审批、幂等或任务事实；不可用时审批账本仍由 Postgres 保证，模型新请求按保守本机限流/预算处理。
- **结构化观测**：全链路使用 `structlog` 输出包含 `thread_id`（单次分诊任务的全局线程唯一ID）、`draft_version`（草稿不可变递增版本号）、`node_name`（当前执行的LangGraph节点名称）、`error_class`（运行或SQL执行错误分类枚举）、`latency_ms`（节点或请求执行耗时毫秒） 的 JSON 日志；环境变量 `LANGFUSE_ENABLED`（是否开启Langfuse链路追踪的环境变量开关） 仅在核心功能稳固后作为可选扩展接入。

---

## 第四部分：开源参考、迭代优先级与验收清单

### 1. GitHub 成熟开源参考
- 服务分层与 LangGraph 持久化架构参考：`JoshuaC215/agent-service-toolkit`、`wassim249/fastapi-langgraph-agent-production-ready-template`；
- 工单分诊与人工审核参考：`sai27031/Issue-triage-agent`、`khairallah17/ai-agent-tickets-management`、`Amar7784/langgraph-support-agent`。

### 2. 分阶段迭代顺序与验收标准（先核心评测与审批执行，后扩展能力）

> **迭代原则**：优先把**数据快照/评测体系**与**分诊核验/审批执行安全闭环**彻底打牢，再推进只读分析、MCP 与可观测扩展，避免功能铺大而核心不闭环。

#### Phase 0（第 1 周前期｜环境落盘验证与小样本数据试采）
- **交付项**：
  - 完成 Docker Desktop/WSL2 与缓存迁移至 `D:` 盘验证；拉起 PostgreSQL 16（`pgvector` + `pg_trgm`）+ Redis 7；
  - 跑通小样本 GitHub 同步（REST 排除 PR + GraphQL `MarkedAsDuplicateEvent`/`UnmarkedAsDuplicateEvent` + 统计全量时间窗 + 评论时间截断）；
  - 核实各 4 分类与确认重复样本的实际可用量，确定并冻结 `eval_snapshot_id`（冻结评测快照ID）、`eval_dev`（开发调参评测集） 与人工复核后的 `eval_holdout`（留出正式测试集） 清单；
  - 实测纯英文/纯中文/中英混合检索效果与单次小样本 Token/成本，设定预算熔断阈值。
- **阶段验收**：
  - 构造 A（切分前创建、切分后新增测试单 B 答案）与 B 样本，验证冻结快照阻断 B 答案回流；日常同步跑完后既有 `eval_snapshot_id`（冻结评测快照ID） 内容哈希零变化；
  - 重复关系单测覆盖普通引用、多处引用、真实重复、撤销重复、跨仓库、指向 PR 与原单未入库 7 种情况。

#### Phase 1（第 1–2 周｜核心闭环：分诊、两层核验、审批状态机与评测底座）
- **交付项**：
  - 落地 `knowledge_snapshot` 与 `triage_workflow` 核心模块；
  - 完成 `triage_graph`（工单分诊与人工审批LangGraph主流程图） 全链路：前置查重 -> 4 分类 + 独立重复字段 -> 追问/混合检索 -> 结构化草稿 -> 两层核验（代码非空/来源 + 忠实度复核）-> 分流审批/转人工 -> 并发安全审批锁 -> `action_executions`（外部动作幂等执行账本表） 幂等记账执行；
  - 完成 `TriageTaskRunner`（单进程后台分诊任务调度与恢复执行器）、启动自愈与支持 `state_snapshot`（SSE连接首帧推送的完整状态快照事件） / `Last-Event-ID`（SSE断线重连时携带的最后已收事件序号请求头） 的 SSE 接口；
  - 跑通 `evals/run_triage_eval.py` 与极简前端（分诊审批页 + 三路检索对比页）。
- **阶段验收**：
  - 引用核验单测覆盖空引用、畸形引用、真实引用但结论不受支持、人工编辑修改/删除引用 4 种情况；
  - 状态机单测验证：驳回不执行、`escalated`（已转人工接管） 禁止直接发原草稿、旧页面旧 `draft_version`（草稿不可变递增版本号） 审批返回 `409`、编辑后 `action_payload`（待执行外部动作的规范JSON计划） 同步更新、非法目标仓库/Webhook 被白名单拒绝；
  - **真实 PostgreSQL 并发与崩溃恢复测试**：两个并发审批仅一个成功；同 `approval_request_id`（审批请求的客户端幂等唯一号） 重试幂等；在外部动作成功与本地落盘之间注入崩溃，验证可核对目标不重发、不可核对 Webhook 进入 `needs_reconciliation`（远端结果未知待人工核对） 不盲重；
  - SSE 与任务恢复测试覆盖晚订阅、页面刷新、断线 `Last-Event-ID`（SSE断线重连时携带的最后已收事件序号请求头） 重连与后端重启，确认无永久 `running`（后台执行中） 任务。

#### Phase 2（第 2–3 周｜只读 Text-to-SQL 与结果正确性评测）
- **交付项**：
  - 落地 `readonly_analytics` 模块：`analytics` 统计视图、`supportgraph_readonly`（PostgreSQL专用最小权限只读数据库角色） 最小权限脚本、`sqlglot` 全 AST 递归白名单、报错分级脱敏、统计口径透明输出与前端统计页；
  - 落地 `evals/run_sql_eval.py`（25 题冻结快照结果语义正确性评测 + 恶意 SQL 绕过测试）。
- **阶段验收**：
  - 用含已回复/未回复/未关闭工单的小数据集核对报表，确认未响应保持 `NULL` 且不悄悄排除；
  - 绕过提示词直接向 SQL 执行模块传入非白名单表、CTE 注入、`pg_sleep`、`pg_catalog`、`SELECT INTO`、`FOR UPDATE` 等查询，均被拦截；超时后事务回滚且连接可继续复用；
  - 构造“可执行但时间窗/分组错误”的 SQL，验证评测评分器准确判为结果不正确。

#### Phase 3（第 3 周后期｜扩展接口、CI 与交付打磨）
- **交付项**：
  - 完成 5 工具轻量 MCP Server（含 `triage_issue`（发起工单分诊MCP工具） 有界等待与 `get_triage_status`（查询分诊状态MCP工具） 续查）；
  - 接入可选 Langfuse 追踪、GitHub Actions CI（单测 + Lint + AST/权限测试）；
  - 输出基于冻结快照的真实 Benchmark 报告与全英文 README（含架构图、完整评测口径表与复现说明）。

#### 第二轮定稿补充验收（各 Phase 的阻塞交付项）
- **快照**：除新增回复 A/B 例外，覆盖截止前评论在截止后编辑、标题/题面加入解决方案、文档 commit 晚于 cutoff、相等时间戳、派生摘要/向量读到 live、尝试改写已冻结标注；均排除或使用有证明的历史版本。运行时检查冻结内容哈希；材料不足时如实缩样，不降低隔离规则凑数。
- **重复与核验**：覆盖 mark/unmark/re-mark、null canonical、分页中断、同秒事件、原单未入库、Top-5 多切片去重；部分支持、closing_note/代码块夹带结论、核查器超时及人工覆盖不得被计为自动通过。
- **审批**：真实 Postgres 并发验证同号同内容重试、同号异内容/异线程、两种渠道冲突、candidate 过期/被新版本替换、配置目标或模式变化、人工重写新 gate、handoff 新审计版本及 dry_run 零外部动作调用；旧版不发送，所有动作可反查批准的完整载荷。
- **恢复与副作用**：分别在审批事务提交后/投递前、gate checkpoint 后/命令确认前、新 gate 建立后收到旧命令、执行状态已变 executing、远端已接收/本地落盘前崩溃。GitHub 查无标记但旧 HTTP 仍在飞行时不得重发；飞书未知结果暂停；一个动作成功、下个失败时前者不重跑，pending 后续动作按核对决策继续或取消。
- **SQL/统计**：覆盖自定义同名函数/schema、CTE 同名遮蔽、列作用域/系统列、regclass 等类型、未知 AST、所有集合分支、LIMIT 哨兵、超宽单元格、声明为空的样本比例、source_scope 默认/合并、公开函数继承权限、视图 owner 与 creator 默认授权。同步新数据后同一 SQL benchmark 的行与 metadata 哈希、参考结果保持不变；更换快照/时间锚点必须显式失败或创建新基准。
- **任务/SSE**：真实事务交错验证快照 H 与 tail 之间提交不丢事件、补发旧事件不倒退新状态、线程序号按提交顺序、过期游标重置、暂停后客户端不无限重连、运行时 watchdog/重启能处理 approved/executing 和未确认命令。
- **交付门槛**：上述安全/恢复反例全部通过，Phase 0 可用数据规模确认，分类/答案/SQL 正确率按冻结协议实测并报告。性能和质量成绩可以低于目标，但不得造数或藏失败；任何安全不变量反例未修复不得交付对应功能。未跑测试只表示“规格待实现验证”，不允许将文档审查结论当运行保证。

---

### 3. 留给实现阶段决定的技术细节
- 多语言 Embedding 具体供应商与模型（优先 OpenAI 兼容远程多语言接口如 `BAAI/bge-m3` 或 `text-embedding-3-small`，写入 `embedding_model`（向量化模型名称） 与 `embedding_dim`（向量维度大小） 元数据）；
- 极简单页前端的具体打包方式（零构建单文件 HTML + Tailwind + Alpine.js/Chart.js 或轻量 Vite + React 静态构建产物）；
- 针对默认仓库 `fastapi/fastapi` 的具体标签冲突表与模块关键词词典初稿；
- 可选第三方 Reranker API 适配及 Alembic 迁移脚本拆分组织方式。
