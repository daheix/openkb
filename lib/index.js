/**
 * dsh-openkb — OpenKB 长期记忆与知识库插件（多项目版）
 *
 * 每个项目目录拥有独立知识库：<项目根>/knowledge-base
 *   - sci   → ~/wsc/sci/knowledge-base           （project=sci）
 *   - pcb3d → ~/wsc/ChinaSimStdio-pcb3d/knowledge-base（project=pcb3d）
 *   - 未知目录 → ~/wsc/knowledge-base（全局兜底，不过滤）
 *
 * 工具执行时通过会话 workingDirectory 自动路由，模型无需传项目参数。
 * PostgreSQL 单库多项目，kb_raw_index.project / kb_embeddings.project 隔离。
 */

import { execFileSync } from 'node:child_process'
import { fileURLToPath } from 'node:url'
import { dirname, join, isAbsolute, resolve, basename } from 'node:path'
import { homedir } from 'node:os'
import { existsSync } from 'node:fs'
import { defineTool } from '@deepseek-ai/dsh-tools'

export const name = 'dsh-openkb'

// tools + workingDirectory（会话工作目录，用于项目路由）
export const inject = ['tools', 'workingDirectory']

const SCRIPT_DIR = join(dirname(fileURLToPath(import.meta.url)), '..', 'scripts')

function expandHome(p) {
  if (!p) return p
  if (p === '~') return homedir()
  if (p.startsWith('~/')) return join(homedir(), p.slice(2))
  return isAbsolute(p) ? p : resolve(process.cwd(), p)
}

/** 已知项目 → { root, kb, project }。未知目录返回全局兜底。 */
function routeProject(cwd) {
  const home = homedir()
  const known = [
    { dir: join(home, 'wsc', 'sci'), project: 'sci', kb: join(home, 'wsc', 'sci', 'knowledge-base') },
    { dir: join(home, 'wsc', 'ChinaSimStdio-pcb3d'), project: 'pcb3d', kb: join(home, 'wsc', 'ChinaSimStdio-pcb3d', 'knowledge-base') },
    { dir: join(home, 'wsc', 'ChinaSimStdio'), project: 'pcb3d', kb: join(home, 'wsc', 'ChinaSimStdio-pcb3d', 'knowledge-base') },
  ]
  if (cwd) {
    for (const k of known) {
      if (cwd === k.dir || cwd.startsWith(k.dir + '/')) return k
    }
  }
  return { dir: join(home, 'wsc'), project: '', kb: expandHome(process.env.OPENKB_ROOT || join(home, 'wsc', 'ChinaSimStdio-pcb3d', 'knowledge-base')) }
}

function runQuery(type, text, kbRoot, project) {
  try {
    const args = type === 'vec' ? ['--vec', text] : type === 'graph' ? ['--graph', text] : [text]
    const result = execFileSync(join(SCRIPT_DIR, 'openkb-query.sh'), args, {
      encoding: 'utf8',
      timeout: 30000,
      env: { ...process.env, OPENKB_ROOT: kbRoot, OPENKB_PROJECT: project || '' },
    })
    return result.trim()
  } catch (e) {
    return `[openkb 错误] ${e.message}`
  }
}

export async function apply(ctx, config) {
  const fallbackKb = expandHome((config && config.kb_root) || join(homedir(), 'wsc', 'ChinaSimStdio-pcb3d', 'knowledge-base'))
  const maxResults = (config && config.max_results) || 5

  ctx.tools.register(defineTool({
    name: 'openkb_search',
    description:
      '检索当前项目的 OpenKB 知识库（按会话工作目录自动路由项目；PostgreSQL FTS 全文 + 向量语义 + 知识图谱）。mode=keyword 关键词全文；mode=vector 向量语义；mode=graph 图谱遍历。适用于查询本项目历史决策、技术方案、项目经验、实体关系。',
    parameters: {
      query: {
        type: 'string',
        required: true,
        description: '要搜索的关键词、自然语言问题或图谱实体名'
      },
      mode: {
        type: 'string',
        enum: ['keyword', 'vector', 'graph'],
        default: 'keyword',
        description: '检索模式：keyword（默认）/ vector / graph'
      }
    },
    timeoutMs: 35000,
    output: {
      schema: {
        type: 'object',
        properties: {
          results: { type: 'array', items: { type: 'object', properties: { text: { type: 'string' }, source: { type: 'string' } }, additionalProperties: false } },
          count: { type: 'number' },
          mode: { type: 'string' },
          project: { type: 'string' },
          message: { type: 'string' }
        },
        additionalProperties: false
      },
      render: (_args, value) => [{
        type: 'text',
        text: value && value.results && value.results.length
          ? `[${value.project || '全局'}知识库] ` + value.results.slice(0, 5).map((r, i) => `${i + 1}. ${r.text}`).join('\n')
          : ((value && value.message) || '未找到相关记忆')
      }]
    },
    async execute(args, exec) {
      const { query, mode = 'keyword' } = args || {}
      if (!query || !String(query).trim()) {
        return { results: [], message: 'query 不能为空' }
      }
      // 会话工作目录 → 项目路由
      let cwd = ''
      try {
        cwd = await ctx.workingDirectory.ensure(exec.agent, exec.signal)
      } catch { /* fail-open：拿不到 cwd 用全局兜底 */ }
      const route = routeProject(cwd)
      const type = mode === 'vector' ? 'vec' : mode
      const result = runQuery(type, String(query), route.kb, route.project)
      if (!result || result.startsWith('[openkb 错误]')) {
        return { results: [], project: route.project || '全局', message: result || '未找到相关记忆' }
      }
      const lines = result.split('\n').map((l) => l.trim()).filter((l) => l.length > 0)
      const dataLines = lines.slice(2) // psql 表头 + 分隔线
      const results = dataLines.slice(0, maxResults).map((l) => ({ text: l, source: 'openkb' }))
      return { results, count: results.length, mode, project: route.project || '全局' }
    }
  }))

  // Agent 主动摄入：完成重要工作后，把产出文档/操作记录写入本项目知识库（Agent 维护的核心动作）
  ctx.tools.register(defineTool({
    name: 'openkb_ingest',
    description:
      '把文档写入当前项目的 OpenKB 知识库（自动向量检索可用）。path 必须在当前项目目录内；增量摄入（hash 去重，未变更秒跳过）。完成重要工作（新方案/新决策/新报告落盘）后调用，使知识可被后续会话检索。',
    parameters: {
      path: {
        type: 'string',
        required: true,
        description: '要摄入的文件或目录（md/txt/csv/log），必须是当前项目目录内的绝对路径'
      }
    },
    timeoutMs: 120000,
    output: {
      schema: {
        type: 'object',
        properties: { ok: { type: 'boolean' }, message: { type: 'string' }, project: { type: 'string' } },
        additionalProperties: false
      },
      render: (_args, value) => [{ type: 'text', text: (value && value.message) || '' }]
    },
    async execute(args, exec) {
      const p = String((args && args.path) || '').trim()
      if (!p || !isAbsolute(p)) return { ok: false, project: '', message: 'path 必须是绝对路径' }
      // 会话工作目录 → 项目路由 + 安全校验：path 必须在项目目录内
      let cwd = ''
      try {
        cwd = await ctx.workingDirectory.ensure(exec.agent, exec.signal)
      } catch { /* 拿不到则退化为仅校验存在性 */ }
      const route = routeProject(cwd)
      const normalized = resolve(p)
      const root = route.project ? route.dir : dirname(normalized) // 未知目录时以目标自身父目录为界
      if (!normalized.startsWith(root + '/') && normalized !== root) {
        return { ok: false, project: route.project || '未知', message: `path 越界：${normalized} 不在项目目录 ${root} 内` }
      }
      if (!existsSync(normalized)) return { ok: false, project: route.project || '未知', message: `路径不存在：${normalized}` }
      try {
        const out = execFileSync(join(SCRIPT_DIR, 'openkb'), ['ingest', normalized], {
          encoding: 'utf8',
          timeout: 120000,
          cwd: route.project ? root : dirname(normalized),
          env: { ...process.env, OPENKB_ROOT: route.kb, OPENKB_PROJECT: route.project, OPENKB_NO_VEC: '1' }
        })
        const last = out.trim().split('\n').filter(Boolean).pop() || '完成'
        return { ok: true, project: route.project || '未知', message: `已摄入（FTS 即时可用，向量由 autosync 30 分钟内补齐）：${last}` }
      } catch (e) {
        return { ok: false, project: route.project || '未知', message: `摄入失败：${e.message}` }
      }
    }
  }))

  console.log(`[dsh-openkb] openkb_search + openkb_ingest ready（多项目路由：sci/pcb3d 按会话目录，兜底=${fallbackKb}）`)
}
