# 工程历史与内部记录

这一组不是新手教程，而是项目整理/审计的历史记录，便于维护者追踪“为什么现在的构建
系统是这样设计的”。

- [编译系统审计与修复记录](build-system-audit.md)：构建系统多轮审计发现的问题、修复、
  重构说明、验证记录和仍然存在的设计限制。
- [工程整理 Backlog 与重构记录](backlog.md)：按阶段记录的工程整理任务和完成情况。

## 使用建议

- 如果你**刚开始使用 SDK**，可以先跳过这里，按 [入门指南](../getting-started/README.md)
  完成编译、烧写和修改。
- 如果你遇到“为什么文档里说不能直接改 vendor 源码”“为什么 `clean` 会删掉整个
  output”“为什么 `firmware` 会检查 stage stamp”等设计问题，可以来这里查背景。
- 历史记录中的旧路径/旧命令名按当时阶段保留；当前有效做法以
  [构建流程详解](../reference/build-flow.md)、[配置系统](../customization/configuration.md)
  和 [编译与烧写](../getting-started/build-and-flash.md) 为准。
