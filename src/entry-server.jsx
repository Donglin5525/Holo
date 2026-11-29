import { renderToString } from 'react-dom/server'
import { LandingPage } from './App.jsx'

// 构建时调用（scripts/build-site.mjs），把首页渲染成静态 HTML。
export function render() {
  return renderToString(<LandingPage />)
}
