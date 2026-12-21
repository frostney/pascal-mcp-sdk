package main

func processUsage(pid int) procStats { return collectProcessTree(pid) }

const maxRSSUnit = 1
