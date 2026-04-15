#!/usr/bin/env node
/**
 * analyze-dependencies.js
 *
 * Task dependency graph analyzer for spec-ultra plugin.
 * Implements topological sorting, critical path analysis, and wave/tier assignment.
 *
 * Requirements: FR-1, FR-2, FR-3, FR-4, FR-6, FR-13, NFR-1, NFR-3, NFR-5, NFR-6
 *
 * ============================================================================
 * JSON SCHEMA DEFINITIONS (FR-13, NFR-5)
 * ============================================================================
 *
 * INPUT SCHEMA (JSON Schema Draft-07):
 * {
 *   "$schema": "http://json-schema.org/draft-07/schema#",
 *   "$id": "https://spec-ultra.dev/schemas/analyze-dependencies-input.json",
 *   "title": "Task Dependency Analysis Input",
 *   "description": "Input format for the analyze-dependencies.js script",
 *   "type": "object",
 *   "required": ["tasks"],
 *   "properties": {
 *     "tasks": {
 *       "type": "array",
 *       "description": "Array of task definitions",
 *       "items": {
 *         "type": "object",
 *         "required": ["id"],
 *         "properties": {
 *           "id": {
 *             "type": ["string", "number"],
 *             "description": "Unique task identifier (e.g., '1', '1.1', 'auth-setup')",
 *             "minLength": 1,
 *             "pattern": "^[a-zA-Z0-9._-]+$"
 *           },
 *           "deps": {
 *             "type": "array",
 *             "description": "Array of task IDs this task depends on (Finish-to-Start)",
 *             "items": { "type": ["string", "number"] },
 *             "default": []
 *           },
 *           "weight": {
 *             "type": "number",
 *             "description": "Task duration/complexity weight for critical path calculation",
 *             "minimum": 0,
 *             "default": 1
 *           },
 *           "title": {
 *             "type": "string",
 *             "description": "Human-readable task title (ignored in analysis)"
 *           }
 *         },
 *         "additionalProperties": true
 *       },
 *       "minItems": 0
 *     }
 *   },
 *   "additionalProperties": false
 * }
 *
 * OUTPUT SCHEMA (JSON Schema Draft-07):
 * {
 *   "$schema": "http://json-schema.org/draft-07/schema#",
 *   "$id": "https://spec-ultra.dev/schemas/analyze-dependencies-output.json",
 *   "title": "Task Dependency Analysis Output",
 *   "description": "Output format from the analyze-dependencies.js script",
 *   "oneOf": [
 *     {
 *       "title": "Success Response",
 *       "type": "object",
 *       "required": ["waves", "criticalPath", "makespan", "taskDetails", "sorted", "clusters", "dependencyHash", "edges"],
 *       "properties": {
 *         "waves": {
 *           "type": "array",
 *           "description": "Tasks grouped by execution wave/tier (Wave 0, Wave 1, ...)",
 *           "items": {
 *             "type": "array",
 *             "items": { "type": "string" },
 *             "description": "Tasks in this wave can execute in parallel"
 *           }
 *         },
 *         "criticalPath": {
 *           "type": "array",
 *           "description": "Ordered list of tasks on the critical path (zero slack)",
 *           "items": { "type": "string" }
 *         },
 *         "makespan": {
 *           "type": "number",
 *           "description": "Total project duration (sum of critical path weights)"
 *         },
 *         "taskDetails": {
 *           "type": "object",
 *           "description": "Per-task scheduling details",
 *           "additionalProperties": {
 *             "type": "object",
 *             "properties": {
 *               "wave": { "type": "integer", "description": "Wave/tier number (0-indexed)" },
 *               "est": { "type": "number", "description": "Earliest Start Time" },
 *               "eft": { "type": "number", "description": "Earliest Finish Time" },
 *               "lst": { "type": "number", "description": "Latest Start Time" },
 *               "lft": { "type": "number", "description": "Latest Finish Time" },
 *               "slack": { "type": "number", "description": "Total float (LST - EST)" }
 *             }
 *           }
 *         },
 *         "sorted": {
 *           "type": "array",
 *           "description": "Topologically sorted task IDs",
 *           "items": { "type": "string" }
 *         },
 *         "clusters": {
 *           "type": "array",
 *           "description": "Independent task clusters (no transitive dependencies between clusters)",
 *           "items": {
 *             "type": "array",
 *             "items": { "type": "string" }
 *           }
 *         },
 *         "dependencyHash": {
 *           "type": "string",
 *           "description": "SHA-256 hash of normalized dependencies for change detection",
 *           "pattern": "^[a-f0-9]{64}$"
 *         },
 *         "edges": {
 *           "type": "array",
 *           "description": "Dependency edges for diagram generation",
 *           "items": {
 *             "type": "object",
 *             "properties": {
 *               "from": { "type": "string", "description": "Dependency task ID" },
 *               "to": { "type": "string", "description": "Dependent task ID" }
 *             }
 *           }
 *         },
 *         "mermaidDiagram": {
 *           "type": ["string", "null"],
 *           "description": "Mermaid flowchart syntax (null if > 20 tasks)"
 *         }
 *       }
 *     },
 *     {
 *       "title": "Error Response",
 *       "type": "object",
 *       "required": ["error", "type", "message"],
 *       "properties": {
 *         "error": { "type": "boolean", "const": true },
 *         "type": {
 *           "type": "string",
 *           "enum": ["INVALID_INPUT", "PARSE_ERROR", "CYCLE_DETECTED", "DANGLING_DEPENDENCY", "SELF_DEPENDENCY", "DUPLICATE_ID", "INVALID_TASK_ID", "RUNTIME_ERROR"]
 *         },
 *         "message": { "type": "string", "description": "Human-readable error message" },
 *         "taskId": { "type": "string", "description": "Task ID where error occurred (if applicable)" },
 *         "taskIndex": { "type": "integer", "description": "0-based index in input array (for line reference)" },
 *         "cycle": { "type": "array", "items": { "type": "string" }, "description": "Cycle path (for CYCLE_DETECTED)" },
 *         "missingDep": { "type": "string", "description": "Missing dependency ID (for DANGLING_DEPENDENCY)" },
 *         "duplicateIndices": { "type": "array", "items": { "type": "integer" }, "description": "Indices of duplicate tasks (for DUPLICATE_ID)" }
 *       }
 *     }
 *   ]
 * }
 *
 * ============================================================================
 * EXAMPLES
 * ============================================================================
 *
 * Example Input (Simple Linear Chain):
 * {
 *   "tasks": [
 *     { "id": "1", "deps": [], "weight": 2 },
 *     { "id": "2", "deps": ["1"], "weight": 3 },
 *     { "id": "3", "deps": ["2"], "weight": 1 }
 *   ]
 * }
 *
 * Example Output (Linear Chain):
 * {
 *   "waves": [["1"], ["2"], ["3"]],
 *   "criticalPath": ["1", "2", "3"],
 *   "makespan": 6,
 *   "taskDetails": {
 *     "1": { "wave": 0, "est": 0, "eft": 2, "lst": 0, "lft": 2, "slack": 0 },
 *     "2": { "wave": 1, "est": 2, "eft": 5, "lst": 2, "lft": 5, "slack": 0 },
 *     "3": { "wave": 2, "est": 5, "eft": 6, "lst": 5, "lft": 6, "slack": 0 }
 *   },
 *   "sorted": ["1", "2", "3"],
 *   "clusters": [["1", "2", "3"]],
 *   "dependencyHash": "abc123...",
 *   "edges": [{ "from": "1", "to": "2" }, { "from": "2", "to": "3" }],
 *   "mermaidDiagram": "```mermaid\nflowchart TD\n..."
 * }
 *
 * Example Input (Parallel Tasks):
 * {
 *   "tasks": [
 *     { "id": "1", "deps": [] },
 *     { "id": "2", "deps": [] },
 *     { "id": "3", "deps": ["1", "2"] }
 *   ]
 * }
 *
 * Example Error (Cycle):
 * {
 *   "error": true,
 *   "type": "CYCLE_DETECTED",
 *   "message": "Cyclic dependency detected: A → B → C → A",
 *   "cycle": ["A", "B", "C", "A"]
 * }
 *
 * Example Error (Duplicate ID):
 * {
 *   "error": true,
 *   "type": "DUPLICATE_ID",
 *   "message": "Duplicate task ID \"1\" found at indices 0 and 3",
 *   "taskId": "1",
 *   "duplicateIndices": [0, 3]
 * }
 *
 * ============================================================================
 * USAGE
 * ============================================================================
 *
 *   echo '{"tasks":[...]}' | node analyze-dependencies.js
 *   node analyze-dependencies.js < input.json
 *   node analyze-dependencies.js input.json
 *
 * Time Complexity: O(V + E) where V = tasks, E = dependencies
 */

import { readFileSync } from 'fs';
import { fileURLToPath } from 'url';
import { createHash } from 'crypto';

// ============================================================================
// Input Validation (FR-14, NFR-3)
// ============================================================================

/**
 * Valid task ID pattern: alphanumeric, dots, underscores, hyphens.
 * Prevents command injection and ensures safe use in file paths/shell commands.
 */
const VALID_TASK_ID_PATTERN = /^[a-zA-Z0-9._-]+$/;

/**
 * Maximum allowed task ID length to prevent buffer overflow attacks.
 */
const MAX_TASK_ID_LENGTH = 100;

/**
 * Sanitize and validate a task ID.
 * Returns the sanitized ID or null if invalid.
 *
 * Requirements: Task 14 (Input Validation)
 *
 * @param {any} id - Raw task ID from input
 * @returns {string|null} Sanitized ID or null if invalid
 */
export function sanitizeTaskId(id) {
  if (id === null || id === undefined) {
    return null;
  }

  // Convert to string
  const strId = String(id).trim();

  // Check length
  if (strId.length === 0 || strId.length > MAX_TASK_ID_LENGTH) {
    return null;
  }

  // Check pattern (prevents injection attacks)
  if (!VALID_TASK_ID_PATTERN.test(strId)) {
    return null;
  }

  return strId;
}

/**
 * Validate input structure and task data before processing.
 * Returns detailed error with taskIndex for line reference.
 *
 * Requirements: Task 14 (Input Validation), NFR-3 (Agent Parseability)
 *
 * Validations performed:
 * - Input has 'tasks' array
 * - Each task has 'id' field
 * - Task IDs are valid format (alphanumeric, dots, underscores, hyphens)
 * - Task IDs are unique (no duplicates)
 * - Dependencies array is valid (if present)
 * - Weight is non-negative number (if present)
 *
 * @param {Object} input - Raw input object
 * @returns {Object} { valid: true } or { valid: false, error: {...} }
 */
export function validateInput(input) {
  // Check input object
  if (!input || typeof input !== 'object') {
    return {
      valid: false,
      error: {
        error: true,
        type: 'INVALID_INPUT',
        message: 'Input must be a JSON object'
      }
    };
  }

  // Check tasks array
  if (!Array.isArray(input.tasks)) {
    return {
      valid: false,
      error: {
        error: true,
        type: 'INVALID_INPUT',
        message: 'Input must have a "tasks" array'
      }
    };
  }

  // Track seen IDs for duplicate detection
  const seenIds = new Map(); // id -> [indices]

  // Validate each task
  for (let i = 0; i < input.tasks.length; i++) {
    const task = input.tasks[i];

    // Check task is object
    if (!task || typeof task !== 'object') {
      return {
        valid: false,
        error: {
          error: true,
          type: 'INVALID_INPUT',
          message: `Task at index ${i} is not an object`,
          taskIndex: i
        }
      };
    }

    // Check task has id
    if (task.id === undefined || task.id === null) {
      return {
        valid: false,
        error: {
          error: true,
          type: 'INVALID_INPUT',
          message: `Task at index ${i} is missing required "id" field`,
          taskIndex: i
        }
      };
    }

    // Sanitize and validate task ID
    const sanitizedId = sanitizeTaskId(task.id);
    if (sanitizedId === null) {
      return {
        valid: false,
        error: {
          error: true,
          type: 'INVALID_TASK_ID',
          message: `Task at index ${i} has invalid ID "${task.id}". IDs must be 1-${MAX_TASK_ID_LENGTH} chars, alphanumeric with dots, underscores, or hyphens only.`,
          taskId: String(task.id),
          taskIndex: i
        }
      };
    }

    // Track for duplicate detection
    if (!seenIds.has(sanitizedId)) {
      seenIds.set(sanitizedId, []);
    }
    seenIds.get(sanitizedId).push(i);

    // Validate deps array if present
    if (task.deps !== undefined && task.deps !== null) {
      if (!Array.isArray(task.deps)) {
        return {
          valid: false,
          error: {
            error: true,
            type: 'INVALID_INPUT',
            message: `Task "${sanitizedId}" at index ${i} has invalid "deps" field - must be an array`,
            taskId: sanitizedId,
            taskIndex: i
          }
        };
      }

      // Validate each dependency ID
      for (let j = 0; j < task.deps.length; j++) {
        const depId = sanitizeTaskId(task.deps[j]);
        if (depId === null) {
          return {
            valid: false,
            error: {
              error: true,
              type: 'INVALID_TASK_ID',
              message: `Task "${sanitizedId}" at index ${i} has invalid dependency ID "${task.deps[j]}" at position ${j}`,
              taskId: sanitizedId,
              taskIndex: i
            }
          };
        }
      }
    }

    // Validate weight if present
    if (task.weight !== undefined && task.weight !== null) {
      if (typeof task.weight !== 'number' || task.weight < 0 || !isFinite(task.weight)) {
        return {
          valid: false,
          error: {
            error: true,
            type: 'INVALID_INPUT',
            message: `Task "${sanitizedId}" at index ${i} has invalid "weight" - must be a non-negative number`,
            taskId: sanitizedId,
            taskIndex: i
          }
        };
      }
    }
  }

  // Check for duplicate IDs
  for (const [id, indices] of seenIds) {
    if (indices.length > 1) {
      return {
        valid: false,
        error: {
          error: true,
          type: 'DUPLICATE_ID',
          message: `Duplicate task ID "${id}" found at indices ${indices.join(' and ')}`,
          taskId: id,
          duplicateIndices: indices
        }
      };
    }
  }

  return { valid: true };
}

// ============================================================================
// Graph Data Structure
// ============================================================================

/**
 * Build adjacency list and reverse adjacency list from task list.
 * @param {Array} tasks - Array of {id, deps, weight} objects
 * @returns {Object} { adjList, reverseAdjList, weights, taskIds }
 */
export function buildGraph(tasks) {
  const adjList = new Map();      // task -> [dependents]
  const reverseAdjList = new Map(); // task -> [dependencies]
  const weights = new Map();      // task -> weight (complexity)
  const taskIds = new Set();

  // Initialize all tasks
  for (const task of tasks) {
    const id = String(task.id);
    taskIds.add(id);
    adjList.set(id, []);
    reverseAdjList.set(id, []);
    weights.set(id, task.weight !== undefined && task.weight !== null ? task.weight : 1);
  }

  // Build edges
  for (const task of tasks) {
    const id = String(task.id);
    const deps = task.deps || [];

    for (const dep of deps) {
      const depId = String(dep);

      // Validate dependency exists
      if (!taskIds.has(depId)) {
        return {
          error: true,
          type: 'DANGLING_DEPENDENCY',
          message: `Task "${id}" depends on "${depId}" which does not exist`,
          taskId: id,
          missingDep: depId
        };
      }

      // Check self-dependency
      if (depId === id) {
        return {
          error: true,
          type: 'SELF_DEPENDENCY',
          message: `Task "${id}" cannot depend on itself`,
          taskId: id
        };
      }

      // Add edge: dep -> id (dep must complete before id)
      adjList.get(depId).push(id);
      reverseAdjList.get(id).push(depId);
    }
  }

  return { adjList, reverseAdjList, weights, taskIds: Array.from(taskIds) };
}

// ============================================================================
// Topological Sort (Kahn's Algorithm)
// ============================================================================

/**
 * Find a cycle in the remaining tasks.
 * @param {Map} adjList
 * @param {Map} reverseAdjList
 * @param {Array} remaining - tasks not yet processed
 * @returns {Array} cycle path
 */
export function findCycle(adjList, reverseAdjList, remaining) {
  const remainingSet = new Set(remaining);
  const visited = new Set();
  const path = [];
  const pathSet = new Set();

  function dfs(node) {
    if (pathSet.has(node)) {
      // Found cycle - extract it
      const cycleStart = path.indexOf(node);
      return [...path.slice(cycleStart), node];
    }
    if (visited.has(node)) {
      return null;
    }

    visited.add(node);
    path.push(node);
    pathSet.add(node);

    for (const next of adjList.get(node) || []) {
      if (remainingSet.has(next)) {
        const cycle = dfs(next);
        if (cycle) return cycle;
      }
    }

    path.pop();
    pathSet.delete(node);
    return null;
  }

  for (const start of remaining) {
    const cycle = dfs(start);
    if (cycle) return cycle;
  }

  return remaining; // Fallback
}

/**
 * Perform topological sort using Kahn's algorithm.
 * Also detects cycles and assigns wave/level numbers.
 *
 * @param {Map} adjList - task -> [dependents]
 * @param {Map} reverseAdjList - task -> [dependencies]
 * @param {Array} taskIds - list of all task IDs
 * @returns {Object} { sorted, waves } or { error, cycle }
 */
export function topologicalSort(adjList, reverseAdjList, taskIds) {
  // Calculate in-degree for each task
  const inDegree = new Map();
  for (const id of taskIds) {
    inDegree.set(id, reverseAdjList.get(id).length);
  }

  // Find initial sources (tasks with no dependencies)
  const queue = [];
  for (const id of taskIds) {
    if (inDegree.get(id) === 0) {
      queue.push(id);
    }
  }

  const sorted = [];
  const waves = [];

  // Process level by level (BFS)
  while (queue.length > 0) {
    const currentWave = [...queue];
    waves.push(currentWave);
    queue.length = 0; // Clear queue

    for (const task of currentWave) {
      sorted.push(task);

      // Reduce in-degree of dependents
      for (const dependent of adjList.get(task)) {
        inDegree.set(dependent, inDegree.get(dependent) - 1);
        if (inDegree.get(dependent) === 0) {
          queue.push(dependent);
        }
      }
    }
  }

  // Check for cycle (not all tasks processed)
  if (sorted.length !== taskIds.length) {
    const remaining = taskIds.filter(id => !sorted.includes(id));
    const cycle = findCycle(adjList, reverseAdjList, remaining);
    return {
      error: true,
      type: 'CYCLE_DETECTED',
      message: `Cyclic dependency detected: ${cycle.join(' → ')}`,
      cycle
    };
  }

  return { sorted, waves };
}

// ============================================================================
// Critical Path Analysis (Forward + Backward Pass)
// ============================================================================

/**
 * Extract the critical path by following zero-slack tasks.
 */
function extractCriticalPath(sorted, adjList, taskDetails, weights) {
  // Find all critical tasks (slack = 0)
  const criticalTasks = sorted.filter(id => taskDetails.get(id).slack === 0);

  if (criticalTasks.length === 0) {
    return sorted.length > 0 ? [sorted[0]] : [];
  }

  // Build the critical path by following the chain
  const criticalSet = new Set(criticalTasks);

  // Find starting point (critical task with no critical predecessors)
  const sources = criticalTasks.filter(id => {
    const deps = Array.from(taskDetails.keys()).filter(
      dep => adjList.get(dep).includes(id)
    );
    return deps.every(dep => !criticalSet.has(dep) || taskDetails.get(dep).slack > 0);
  });

  if (sources.length === 0 && criticalTasks.length > 0) {
    sources.push(criticalTasks[0]);
  }

  // DFS to find longest critical path
  function findLongestPath(current, visited) {
    if (visited.has(current)) return [];
    visited.add(current);

    const dependents = adjList.get(current).filter(d => criticalSet.has(d));

    if (dependents.length === 0) {
      return [current];
    }

    let longestSubpath = [];
    for (const next of dependents) {
      const subpath = findLongestPath(next, new Set(visited));
      if (subpath.length > longestSubpath.length) {
        longestSubpath = subpath;
      }
    }

    return [current, ...longestSubpath];
  }

  let longestPath = [];
  for (const source of sources) {
    const p = findLongestPath(source, new Set());
    if (p.length > longestPath.length) {
      longestPath = p;
    }
  }

  return longestPath.length > 0 ? longestPath : criticalTasks;
}

/**
 * Calculate critical path using CPM (Critical Path Method).
 *
 * @param {Array} sorted - topologically sorted task IDs
 * @param {Map} adjList - task -> [dependents]
 * @param {Map} reverseAdjList - task -> [dependencies]
 * @param {Map} weights - task -> duration/weight
 * @returns {Object} { criticalPath, makespan, taskDetails }
 */
export function calculateCriticalPath(sorted, adjList, reverseAdjList, weights) {
  const taskDetails = new Map();

  // Initialize task details
  for (const id of sorted) {
    taskDetails.set(id, {
      est: 0,  // Earliest Start Time
      eft: 0,  // Earliest Finish Time
      lst: 0,  // Latest Start Time
      lft: 0,  // Latest Finish Time
      slack: 0 // Float
    });
  }

  // Forward Pass: Calculate EST and EFT
  for (const id of sorted) {
    const deps = reverseAdjList.get(id);
    let maxEft = 0;

    for (const dep of deps) {
      const depDetail = taskDetails.get(dep);
      if (depDetail.eft > maxEft) {
        maxEft = depDetail.eft;
      }
    }

    const detail = taskDetails.get(id);
    detail.est = maxEft;
    detail.eft = maxEft + weights.get(id);
  }

  // Find makespan (maximum EFT)
  let makespan = 0;
  for (const id of sorted) {
    const eft = taskDetails.get(id).eft;
    if (eft > makespan) {
      makespan = eft;
    }
  }

  // Backward Pass: Calculate LST and LFT
  // Process in reverse topological order
  for (let i = sorted.length - 1; i >= 0; i--) {
    const id = sorted[i];
    const detail = taskDetails.get(id);
    const dependents = adjList.get(id);

    if (dependents.length === 0) {
      // Sink node
      detail.lft = makespan;
      detail.lst = makespan - weights.get(id);
    } else {
      // Find minimum LST of dependents
      let minLst = Infinity;
      for (const dep of dependents) {
        const depDetail = taskDetails.get(dep);
        if (depDetail.lst < minLst) {
          minLst = depDetail.lst;
        }
      }
      detail.lft = minLst;
      detail.lst = minLst - weights.get(id);
    }

    // Calculate slack
    detail.slack = detail.lst - detail.est;
  }

  // Extract critical path (tasks with zero slack)
  const criticalPath = extractCriticalPath(sorted, adjList, taskDetails, weights);

  // Convert taskDetails to plain object
  const taskDetailsObj = {};
  for (const [id, detail] of taskDetails) {
    taskDetailsObj[id] = { ...detail };
  }

  return { criticalPath, makespan, taskDetails: taskDetailsObj };
}

// ============================================================================
// Wave Assignment
// ============================================================================

/**
 * Assign wave numbers to each task based on their level in the DAG.
 *
 * @param {Array} waves - array of arrays from topological sort
 * @returns {Map} taskId -> waveNumber
 */
export function assignWaves(waves) {
  const waveMap = new Map();
  for (let i = 0; i < waves.length; i++) {
    for (const task of waves[i]) {
      waveMap.set(task, i);
    }
  }
  return waveMap;
}

// ============================================================================
// Independent Cluster Identification (FR-8)
// ============================================================================

/**
 * Identify independent task clusters using connected components.
 * A cluster is a group of tasks connected by dependencies (in either direction).
 * Tasks in different clusters have no transitive dependencies and can be
 * executed completely independently.
 *
 * Uses BFS to find connected components in the undirected graph.
 *
 * @param {Map} adjList - task -> [dependents]
 * @param {Map} reverseAdjList - task -> [dependencies]
 * @param {Array} taskIds - list of all task IDs
 * @returns {Array} Array of clusters, each cluster is an array of task IDs
 */
export function identifyClusters(adjList, reverseAdjList, taskIds) {
  const visited = new Set();
  const clusters = [];

  for (const startTask of taskIds) {
    if (visited.has(startTask)) continue;

    // BFS to find all connected tasks (treating graph as undirected)
    const cluster = [];
    const queue = [startTask];
    visited.add(startTask);

    while (queue.length > 0) {
      const task = queue.shift();
      cluster.push(task);

      // Add neighbors from forward edges (dependents)
      for (const dependent of adjList.get(task) || []) {
        if (!visited.has(dependent)) {
          visited.add(dependent);
          queue.push(dependent);
        }
      }

      // Add neighbors from backward edges (dependencies)
      for (const dependency of reverseAdjList.get(task) || []) {
        if (!visited.has(dependency)) {
          visited.add(dependency);
          queue.push(dependency);
        }
      }
    }

    clusters.push(cluster);
  }

  return clusters;
}

// ============================================================================
// Dependency Hash (FR-12)
// ============================================================================

/**
 * Compute a deterministic hash of task dependencies for change detection.
 * The hash only considers task IDs and their dependencies, ignoring
 * cosmetic fields like title, weight, or description.
 *
 * Requirements: FR-12
 *
 * @param {Array} tasks - Array of {id, deps, ...} objects
 * @returns {string} Hex-encoded SHA-256 hash
 */
export function computeDependencyHash(tasks) {
  // Normalize: sort tasks by ID, then sort each task's deps
  const normalized = tasks
    .map(t => ({
      id: String(t.id),
      deps: (t.deps || []).map(String).sort()
    }))
    .sort((a, b) => a.id.localeCompare(b.id));

  // Create deterministic string representation
  const content = JSON.stringify(normalized);

  // Compute SHA-256 hash
  return createHash('sha256').update(content).digest('hex');
}

// ============================================================================
// Mermaid Diagram Generation (FR-13)
// ============================================================================

/**
 * Generate a Mermaid flowchart diagram from analysis results.
 * Only generates diagram for graphs with fewer than 20 tasks.
 *
 * Requirements: FR-13
 *
 * @param {Object} result - Analysis result from analyze(), must include edges array
 * @returns {string|null} Mermaid diagram syntax or null if too many tasks
 */
export function generateMermaidDiagram(result) {
  if (!result || result.error) {
    return null;
  }

  const taskCount = result.sorted ? result.sorted.length : 0;

  // Only generate for graphs < 20 tasks
  if (taskCount >= 20) {
    return null;
  }

  if (taskCount === 0) {
    return '```mermaid\nflowchart TD\n    %% Empty graph\n```';
  }

  const lines = ['```mermaid', 'flowchart TD'];

  // Add legend/annotation
  lines.push('    %% Task Dependency Graph');
  lines.push('    %% Critical path tasks are highlighted in red');
  lines.push('');

  // Build node definitions
  const criticalSet = new Set(result.criticalPath || []);

  // Define nodes with their labels
  for (const taskId of result.sorted) {
    const label = escapeForMermaid(`Task ${taskId}`);

    if (criticalSet.has(taskId)) {
      lines.push(`    ${sanitizeId(taskId)}[${label}]:::critical`);
    } else {
      lines.push(`    ${sanitizeId(taskId)}[${label}]`);
    }
  }

  // Add edges if available
  if (result.edges && result.edges.length > 0) {
    lines.push('');
    lines.push('    %% Dependencies');
    for (const edge of result.edges) {
      lines.push(`    ${sanitizeId(edge.from)} --> ${sanitizeId(edge.to)}`);
    }
  }

  // Add style definitions
  lines.push('');
  lines.push('    %% Styles');
  lines.push('    classDef critical fill:#ff6b6b,stroke:#c0392b,stroke-width:2px,color:#fff');

  lines.push('```');

  return lines.join('\n');
}

/**
 * Sanitize task ID for use as Mermaid node ID.
 * Mermaid node IDs should be alphanumeric with underscores.
 */
function sanitizeId(id) {
  // Replace dots and dashes with underscores, prefix with T if starts with number
  let safe = String(id).replace(/[.-]/g, '_');
  if (/^\d/.test(safe)) {
    safe = 'T' + safe;
  }
  return safe;
}

/**
 * Escape special characters for Mermaid labels.
 */
function escapeForMermaid(text) {
  return String(text)
    .replace(/"/g, "'")
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/\[/g, '&#91;')
    .replace(/\]/g, '&#93;');
}

// ============================================================================
// Main Analysis Function
// ============================================================================

/**
 * Analyze task dependencies and generate parallelization scheme.
 *
 * Requirements: FR-1, FR-2, FR-3, FR-4, FR-6, FR-8, FR-12, FR-13
 *
 * @param {Object} input - { tasks: [{id, deps, weight}] }
 * @returns {Object} analysis result or error
 */
export function analyze(input) {
  // Comprehensive input validation (Task 14)
  const validation = validateInput(input);
  if (!validation.valid) {
    return validation.error;
  }

  // Handle empty task list
  if (input.tasks.length === 0) {
    return {
      waves: [],
      criticalPath: [],
      makespan: 0,
      taskDetails: {},
      sorted: [],
      clusters: [],
      dependencyHash: computeDependencyHash([]),
      edges: [],
      mermaidDiagram: null
    };
  }

  // Build graph
  const graphResult = buildGraph(input.tasks);
  if (graphResult.error) {
    return graphResult;
  }

  const { adjList, reverseAdjList, weights, taskIds } = graphResult;

  // Topological sort
  const sortResult = topologicalSort(adjList, reverseAdjList, taskIds);
  if (sortResult.error) {
    return sortResult;
  }

  const { sorted, waves } = sortResult;

  // Calculate critical path
  const { criticalPath, makespan, taskDetails } = calculateCriticalPath(
    sorted, adjList, reverseAdjList, weights
  );

  // Add wave numbers to task details
  const waveMap = assignWaves(waves);
  for (const id of taskIds) {
    taskDetails[id].wave = waveMap.get(id);
  }

  // Identify independent clusters (FR-8)
  const clusters = identifyClusters(adjList, reverseAdjList, taskIds);

  // Compute dependency hash for change detection (FR-12)
  const dependencyHash = computeDependencyHash(input.tasks);

  // Extract edges for diagram generation (FR-13)
  const edges = [];
  for (const task of input.tasks) {
    const id = String(task.id);
    for (const dep of (task.deps || [])) {
      edges.push({ from: String(dep), to: id });
    }
  }

  // Build result object
  const result = {
    waves,
    criticalPath,
    makespan,
    taskDetails,
    sorted,
    clusters,
    dependencyHash,
    edges
  };

  // Generate Mermaid diagram for small graphs (FR-13)
  result.mermaidDiagram = generateMermaidDiagram(result);

  return result;
}

// ============================================================================
// CLI Interface
// ============================================================================

async function main() {
  const args = process.argv.slice(2);
  let input;

  try {
    if (args.length > 0 && args[0] !== '-') {
      // Read from file
      const content = readFileSync(args[0], 'utf-8');
      input = JSON.parse(content);
    } else {
      // Read from stdin
      const chunks = [];
      for await (const chunk of process.stdin) {
        chunks.push(chunk);
      }
      const content = Buffer.concat(chunks).toString('utf-8');
      input = JSON.parse(content);
    }
  } catch (err) {
    console.error(JSON.stringify({
      error: true,
      type: 'PARSE_ERROR',
      message: `Failed to parse input: ${err.message}`
    }));
    process.exit(1);
  }

  const result = analyze(input);
  console.log(JSON.stringify(result, null, 2));

  if (result.error) {
    process.exit(1);
  }
}

// Run CLI if executed directly
const isMain = process.argv[1] && fileURLToPath(import.meta.url) === process.argv[1];
if (isMain) {
  main().catch(err => {
    console.error(JSON.stringify({
      error: true,
      type: 'RUNTIME_ERROR',
      message: err.message
    }));
    process.exit(1);
  });
}
