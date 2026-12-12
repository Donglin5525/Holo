import { StrictMode } from 'react'
import { createRoot, hydrateRoot } from 'react-dom/client'
import './index.css'
import App from './App.jsx'
import { isLandingRoute } from './landing/content'

const container = document.getElementById('root')
const root = (
  <StrictMode>
    <App />
  </StrictMode>
)

// 首页在构建时已渲染进 HTML，接上即可；承接页没有预渲染，直接渲染。
if (isLandingRoute(window.location.pathname)) {
  hydrateRoot(container, root)
} else {
  createRoot(container).render(root)
}
