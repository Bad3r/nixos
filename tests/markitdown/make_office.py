import docx, openpyxl, pptx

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
