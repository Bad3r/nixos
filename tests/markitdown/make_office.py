# Copyright (c) 2026 Bad3r
"""Write sample.docx, sample.pptx and sample.xlsx with one line of text each."""

import docx
import openpyxl
import pptx

document = docx.Document()
document.add_paragraph("MarkItDown docx check")
document.save("sample.docx")
slides = pptx.Presentation()
slide = slides.slides.add_slide(slides.slide_layouts[0])
slide.shapes.title.text = "MarkItDown pptx check"
slides.save("sample.pptx")
workbook = openpyxl.Workbook()
workbook.active.append(["MarkItDown xlsx check"])
workbook.save("sample.xlsx")
