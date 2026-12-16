/**
 * dsh-openkb — OpenKB 长期记忆与知识库插件
 *
 * 提供对 OpenKB 知识库的检索能力：
 *   kb_search: 关键词/向量混合检索，返回相关知识页及片段
 *
 * 设计原则：
 *   - 不修改 dsh 核心，仅通过 ctx.tools.register 注册工具
 *   - 所有数据通过 shell 脚本与 SQLite/PostgreSQL 交互，保持解耦
 *   - 失败开放：检索失败时返回空结果，不阻塞对话
 */

import { execFileSync } from 'node:child_process'
import { fileURLToPath } from 'node:url'
import { dirname, join, isAbsolute, resolve } from 'node:path'
import { homedir } from 'node:os'
import { defineTool } from '@deepseek-ai/dsh-tools'

export const name = 'dsh-openkb'

// 只需 tools 注入；知识库数据由 scripts/openkb*.sh 访问，插件只管装配（铁律 19）
export const inject = ['tools']

const SCRIPT_DIR = join(dirname(fileURLToPath(import.meta.url)), '..', 'scripts')

function expandHome(p) {
  if (!p) return join(homedir(), 'wsc', 'knowledge-base')
  if (p === '~') return homedir()
  if (p.startsWith('~/')) return join(homedir(), p.slice(2))
  return isAbsolute(p) ? p : resolve(process.cwd(), p)
}

function runQuery(type, text, kbRoot) {
  try {
    const args = type === 'vec' ? ['--vec', text] : type === 'graph' ? ['--graph', text] : [text]
    const result = execFileSync(join(SCRIPT_DIR, 'openkb-query.sh'), args, {
      encoding: 'utf8',
      timeout: 30000,
      env: { ...process.env, OPENKB_ROOT: kbRoot },
    })
    return result.trim()
  } catch (e) {
    return `[openkb 错误] ${e.message}`
  }
}

export async function apply(ctx, config) {
  const kbRoot = expandHome(config && config.kb_root)
  const maxResults = (config && config.max_results) || 5

  ctx.tools.register(defineTool({
    name: 'openkb_search',
    description:
      '在 OpenKB 统一知识库中检索（PostgreSQL FTS 全文 + bge-m3 向量语义 + 知识图谱）。mode=keyword 关键词全文；mode=vector 向量语义；mode=graph 图谱遍历。适用于查询历史决策、技术方案、项目经验、实体关系。',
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
          message: { type: 'string' },
          raw: { type: 'string' },
        },
        additionalProperties: false,
      },
      render: (_args, value) => [{
        type: 'text',
        text: value && value.results && value.results.length
          ? value.results.slice(0, 5).map((r, i) => `${i + 1}. ${r.text}`).join('\n')
          : ((value && value.message) || '未找到相关记忆'),
      }],
    },
    async execute(args) {
      const { query, mode = 'keyword' } = args || {}
      if (!query || !String(query).trim()) {
        return { results: [], message: 'query 不能为空' }
      }
      const type = mode === 'vector' ? 'vec' : mode
      const result = runQuery(type, String(query), kbRoot)
      if (!result || result.startsWith('[openkb 错误]')) {
        return { results: [], message: result || '未找到相关记忆' }
      }
      const lines = result.split('\n').map((l) => l.trim()).filter((l) => l.length > 0)
      // psql 输出前两行为表头与分隔线
      const dataLines = lines.slice(2)
      const results = dataLines.slice(0, maxResults).map((l) => ({ text: l, source: 'openkb' }))
      return { results, count: results.length, mode, raw: result.slice(0, 2000) }
    }
  }))

  console.log(`[dsh-openkb] plugin loaded: openkb_search ready (kb_root=${kbRoot})`)
}
