// 构建官网：先出客户端产物，再把首页渲染成静态 HTML 写进 dist/index.html，
// 让不执行脚本的搜索引擎也能读到正文。
import { readFile, writeFile } from 'node:fs/promises'
import { pathToFileURL } from 'node:url'
import { build } from 'vite'

import { appStoreUrl } from '../src/landing/content.js'
import { generateAllSitePages } from './generate-site-pages.mjs'

const SSR_DIR = 'node_modules/.holo-prerender'
const ROOT_TAG = '<div id="root"></div>'

await generateAllSitePages()
await build({ logLevel: 'warn' })
await build({ logLevel: 'warn', build: { ssr: 'src/entry-server.jsx', outDir: SSR_DIR, emptyOutDir: true } })

const { render } = await import(pathToFileURL(`${SSR_DIR}/entry-server.js`).href)
const page = await render()

// 渲染结果必须带正文和下载入口，否则首页又变回空壳。
if (!page.includes('<h1') || !page.includes(`href="${appStoreUrl}"`)) {
  throw new Error('首页预渲染结果缺少正文或 App Store 下载入口')
}

const file = new URL('../dist/index.html', import.meta.url)
const template = await readFile(file, 'utf8')

if (!template.includes(ROOT_TAG)) {
  throw new Error('dist/index.html 里找不到空的 <div id="root"></div>')
}

await writeFile(file, template.replace(ROOT_TAG, `<div id="root">${page}</div>`))
